#include <math.h>
#include <esp_sleep.h>
#include <driver/gpio.h>
#include <esp_task_wdt.h>
#include "radiator.h"

#define IO_PIN_COMMAND 15

#define REGUL_PERIOD_MS      5000
#define READ_TEMP_PERIOD_MS  1000
#define STAB_TEMP_PERIOD_MS 10000
#define LINE_SPEED_MS        1000
#define SETUP_MAX_MS         5000
#define LOK_LONG_PRESS_MS    1500   // appui long LOK → sauvegarde des consignes en NVS
#define INC_DEC_HOLD_START_MS 1000  // maintien inc/dec avant répétition auto
#define INC_DEC_REPEAT_MS      200  // période de répétition pendant le maintien

#define MAX_TEMP_ERROR  uint(MAX_TEMP_ERROR_MS / READ_TEMP_PERIOD_MS)

static void on_message(void* context, String& sub_topic, String& message) {

    JsonDocument document;
    DeserializationError error = deserializeJson(document, message);
    if (error) {

        Serial.println("MQTT unexpected message: " + message);
        Serial.println(error.f_str());
        return;
    }

    if (!document.containsKey("command")) {
        Serial.println("MQTT unsupported message: " + message);
        return;
    }

    String command = document["command"];
    Serial.println("Command := " + command);
    Radiator* radiator = (Radiator*)context;

    if ((command == "power") && document.containsKey("state")) {

        String state = document["state"];
        state.toLowerCase();
        Serial.println("power := " + state);
        radiator->set_power_state(!((state == "false") || (state == "0")));

    } else if ((command == "temp") && document.containsKey("eco") && document.containsKey("order")) {

        String eco_s = document["eco"];
        eco_s.toLowerCase();
        radiator->get_temp()->set_eco_mode(!((eco_s == "false") || (eco_s == "0")));
        String value = document["order"];
        Serial.println("temp := " + value);
        radiator->get_temp()->set_value(value.toDouble());
        radiator->update_temp_display();   // reflète aussitôt consigne + ECO à l'écran

    } else if (command == "info") {

        JsonDocument doc;
        doc["version"]   = String(VERSION);
        doc["eco"]       = radiator->get_temp()->get_eco_mode();  // mode éco actif (bool)
        doc["order"]     = radiator->get_temp()->get_ref_deg();   // consigne normale
        doc["order_eco"] = radiator->get_temp()->get_eco_deg();   // consigne éco
        radiator->send_mqtt("info", doc);

    } else if (command == "reboot") {

        Serial.println("Force remote REBOOT");
        delay(2000);
        ESP.restart();

    } else {

        Serial.println("MQTT unsupported command: " + message);
    }
}

Radiator::Radiator(uint loop_time_ms) {

    if (wifi_setup()) {

        Serial.println("[Setup] AP mode — waiting for WiFi config");
    } else {

        Serial.println("[Setup] Radiator — working...");
    }

    this->loop_time_ms = loop_time_ms;

    // MQTT
    this->mqtt_temp_period = NULL;
    this->mqtt             = mqtt_create(on_message, this);

    // App. init.
    this->powered        = g_config.powered;   // état marche/arrêt restauré depuis la NVS
    this->temp_error     = MAX_TEMP_ERROR;
    this->lok_hold_count = 0;

    // BUTTON
    button_create();

    // TEMP
    this->read_temp_period = new Period(READ_TEMP_PERIOD_MS, loop_time_ms);
    this->temp             = temp_create();

    // SCREEN
    this->line_speed = uint(LINE_SPEED_MS / loop_time_ms);
    this->screen     = screen_create();
    if (this->powered) {
        this->screen->display_eco(this->temp->get_eco_mode());   // sync flag ECO avec l'état réel
        this->screen->display_temp_ref(this->temp->get_value());
        this->screen->display_temp_read(88.8);
    } else {
        // Restauré à l'arrêt : écran noir, pas de chauffe (le relais reste LOW ci-dessous).
        this->screen->backlight(false);
        this->screen->clear();
    }

    // REGUL
    pinMode(IO_PIN_COMMAND, OUTPUT);
    this->io_out_command = LOW;
    digitalWrite(IO_PIN_COMMAND, this->io_out_command);
    this->meas_temp_deg  = 0;
    this->out_command_ms = 0;
    this->pid_temp_deg   = this->temp->get_value();
    this->regulator     = new PID(&this->meas_temp_deg, &this->out_command_ms, &this->pid_temp_deg,
                                  2, 5, 1, DIRECT);
    this->window_start_ms = millis();
    this->regulator->SetOutputLimits(0, REGUL_PERIOD_MS);
    this->regulator->SetMode(AUTOMATIC);
}

void Radiator::set_power_state(bool powered) {

    bool state_changed = (this->powered != powered);
    this->powered = powered;

    // Persistance NVS uniquement sur un vrai changement marche/arrêt (sinon cette
    // fonction, aussi appelée pour redessiner la vue, écrirait à chaque appui).
    // On mémorise l'état pour le restaurer après coupure secteur, et l'état du
    // mode éco à l'extinction.
    if (state_changed) {
        g_config.powered = powered;
        if (!powered) {
            g_config.eco_mode = this->temp->get_eco_mode();
        }
        config_save();
    }

    if (this->powered) {
        if (this->screen->init()) {
            this->screen->display_eco(this->temp->get_eco_mode());   // sync flag ECO avec l'état réel
            this->screen->display_temp_read(this->meas_temp_deg);
            this->screen->display_temp_ref(this->pid_temp_deg);
            this->screen->backlight(true);
        }
    } else {
        this->screen->backlight(false);
        this->screen->clear();
    }
}

void Radiator::update_temp_display(void) {

    // Resynchronise l'affichage après un changement de consigne/mode éco venu
    // d'ailleurs que des boutons (ex. commande MQTT). Le flag ECO du Screen
    // n'est sinon mis à jour qu'à l'appui bouton.
    this->screen->display_eco(this->temp->get_eco_mode());
    if (this->powered) {
        this->pid_temp_deg = this->temp->get_value();
        this->screen->display_temp_ref(this->pid_temp_deg);
        this->screen->display_temp_read(this->meas_temp_deg);
    }
}

void Radiator::enter_low_power(void) {

    // Mode basse consommation à l'arrêt : on endort l'ESP32 en light sleep
    // (l'exécution reprend ici-même au réveil, l'état RAM est conservé).
    // Le seul réveil possible est le niveau bas de BUTTON_PWR (bouton appuyé →
    // GND) : on court-circuite donc volontairement l'anti-rebond logiciel.
    Serial.println("[Power] OFF → light sleep (réveil sur BUTTON_PWR)");
    Serial.flush();

    // WDT désactivé pendant toute la phase (attentes de durée indéterminée + sommeil).
    esp_task_wdt_delete(NULL);

    // 1. L'extinction se fait par appui long : PWR est encore enfoncé ici. On
    //    attend son relâchement AVANT de dormir. Dormir avec la broche déjà au
    //    niveau bas rendrait le réveil-sur-niveau-bas instable/inopérant.
    while (digitalRead(BUTTON_PWR) == LOW) {
        delay(10);
    }
    delay(50);                        // anti-rebond

    // 2. Armer le réveil GPIO (niveau bas = appui) puis dormir.
    gpio_wakeup_enable((gpio_num_t)BUTTON_PWR, GPIO_INTR_LOW_LEVEL);
    esp_sleep_enable_gpio_wakeup();
    esp_light_sleep_start();          // <-- CPU en pause jusqu'au prochain appui PWR
    gpio_wakeup_disable((gpio_num_t)BUTTON_PWR);

    // 3. Attendre le relâchement de l'appui de réveil, sinon il serait
    //    réinterprété par la logique « allumé » comme une demande d'extinction
    //    (PWR maintenu = séquence OFF) → rendormissement immédiat.
    while (digitalRead(BUTTON_PWR) == LOW) {
        delay(10);
    }
    delay(50);                        // anti-rebond après relâchement

    esp_task_wdt_add(NULL);

    // On a potentiellement dormi longtemps (millis() a sauté) : réarmer les
    // horodatages du ping-watchdog pour éviter une fausse bascule en mode AP.
    wifi_reset_ping_watchdog();

    Serial.println("[Power] Réveil sur BUTTON_PWR");
}

void Radiator::get_mqtt_power(JsonDocument& document) {

    document["state"] = this->powered;
}

void Radiator::get_mqtt_temp(JsonDocument& document) {

    document["eco"]   = this->temp->get_eco_mode();
    document["order"] = this->temp->get_value();
}

void Radiator::signal_temp_error(bool in_error) {

    // Transition d'état d'erreur capteur : trace + notification MQTT.
    // (L'affichage écran "Err" est géré en continu par display_temp_read.)
    Serial.println(in_error ? "[Temp] Capteur en erreur" : "[Temp] Capteur rétabli");
    JsonDocument doc;
    doc["error"] = in_error;
    this->send_mqtt("error", doc);
}

void Radiator::set_heat_relay(byte state) {

    // Commande du relais de chauffe. N'agit (et ne notifie) que sur changement
    // d'état : écran + message MQTT "heat" à chaque transition ON/OFF.
    if (state != this->io_out_command) {
        this->io_out_command = state;
        digitalWrite(IO_PIN_COMMAND, state);
        this->screen->display_heat(state);
        JsonDocument doc;
        doc["heat"] = (state == HIGH);
        this->send_mqtt("heat", doc);
    }
}

bool Radiator::send_mqtt_temp(void) {

    JsonDocument local_doc;
    local_doc["measure"] = this->meas_temp_deg;
    return send_mqtt(String("meas"), local_doc);
}

bool Radiator::send_mqtt(String action, JsonDocument& document) {

    String message;
    document["action"]  = action;
    document["name"] = g_config.hostname;
    serializeJson(document, message);
    return this->mqtt->publish(message); 
}

bool Radiator::refresh_power_state(bool power_button_state, bool button_state_changed) {

    if (this->powered) {
        if (power_button_state) {
            if (this->screen->refresh_power_state(button_state_changed, this->line_speed)) {
                digitalWrite(IO_PIN_COMMAND, LOW);
                this->set_power_state(false);
                JsonDocument doc;
                this->get_mqtt_power(doc);
                this->send_mqtt("power", doc);
            }
        } else if (button_state_changed) {
            this->set_power_state(true);
            JsonDocument doc;
            this->get_mqtt_power(doc);
            this->send_mqtt("power", doc);
        }
    } else if (power_button_state && button_state_changed) {
        this->set_power_state(true);
        JsonDocument doc;
        this->get_mqtt_power(doc);
        this->send_mqtt("power", doc);
    }
    return this->powered;
}

void Radiator::loop(void) {

    // wifi_loop() returns true in STA mode (app runs), false in AP mode (paused).
    if (wifi_loop()) {

        // App. stuff
        bool any_changed = button_refresh_state(this->loop_time_ms);
        bool pwr_changed = button(BUTTON_PWR)->changed();   // transition propre au bouton PWR

        if (refresh_power_state(button(BUTTON_PWR)->get_state(), pwr_changed)) {

            // Alimenté : interface et lecture capteur actives. La lecture tourne
            // même en état d'erreur (temp_error == 0) afin que la régulation
            // puisse reprendre automatiquement si le capteur redevient valide.
            this->screen->update_backlight(this->loop_time_ms);

            // Appui long sur LOK → sauvegarde des consignes (normale + éco) en NVS.
            // Le seuil n'est franchi qu'une fois par maintien (latch jusqu'au relâché).
            uint lok_long_press = uint(LOK_LONG_PRESS_MS / this->loop_time_ms);
            if (button(BUTTON_LOK)->get_state()) {
                if (this->lok_hold_count < lok_long_press) {
                    if (++this->lok_hold_count == lok_long_press) {
                        g_config.temp_ref = this->temp->get_ref_deg();
                        g_config.temp_eco = this->temp->get_eco_deg();
                        config_save();
                        Serial.println("[LOK] Consignes sauvegardées en NVS");
                        // Retour visuel : bannière "SAUVE" puis restauration de la vue.
                        this->screen->display_saved();
                        delay(800);
                        if (this->screen->init()) {
                            this->screen->display_temp_ref(this->pid_temp_deg);
                            this->screen->display_temp_read(this->meas_temp_deg);
                        }
                    }
                }
            } else {
                this->lok_hold_count = 0;
            }

            bool dec = button(BUTTON_DEC)->get_state();
            bool inc = button(BUTTON_INC)->get_state();

            if (dec && inc) {
                Serial.println("Force REBOOT");
                while (true);

            } else if (dec || inc) {

                // Un appui = un seul pas de STEP_TEMP_DEG (0,25°).
                // Si le bouton reste maintenu plus de INC_DEC_HOLD_START_MS (1 s),
                // on répète un pas toutes les INC_DEC_REPEAT_MS, jusqu'au relâché.
                static uint hold_count = 0;
                bool do_step = false;

                if (any_changed) {

                    // Front montant : nouvel appui → un pas immédiat
                    hold_count = 0;
                    do_step    = true;
                } else {

                    // Bouton maintenu : on attend 1 s, puis répétition cadencée
                    hold_count++;
                    uint start  = uint(INC_DEC_HOLD_START_MS / this->loop_time_ms);
                    uint period = uint(INC_DEC_REPEAT_MS     / this->loop_time_ms);
                    if (period == 0) period = 1;
                    if (hold_count >= start && ((hold_count - start) % period) == 0) {
                        do_step = true;
                    }
                }

                if (do_step) {

                    if (inc) {
                        this->temp->inc();
                    } else {
                        this->temp->dec();
                    }
                    JsonDocument doc;
                    this->get_mqtt_temp(doc);
                    this->send_mqtt("temp", doc);
                }

            } else if (any_changed) {

                if (button(BUTTON_SET)->get_state()) {
                    this->screen->display_info();
                    // En sortie d'info (retour vue normale), redessine consigne +
                    // température + ECO. En entrée d'info, ces dessins sont no-op
                    // (gardés par power_side dans le Screen).
                    this->update_temp_display();
                }
                #if DEBUG_TRACE
                if (button(BUTTON_LOK)->get_state()) {
                    Serial.println("Lock pushed");
                }
                #endif
                if (button(BUTTON_ECO)->get_state()) {
                    bool eco_mode = !this->temp->get_eco_mode();
                    this->temp->set_eco_mode(eco_mode);
                    JsonDocument doc;
                    this->get_mqtt_temp(doc);
                    this->send_mqtt("temp", doc);
                    this->screen->display_eco(eco_mode);
                    delay(500);
                }
            }

            // Mise à jour consigne écran
            double value = this->temp->get_value();
            if (value != this->pid_temp_deg) {
                this->pid_temp_deg = value;
                this->screen->display_temp_ref(value);
            }

            // Lecture température
            if (this->read_temp_period->loop()) {

                value = temp->read();
                this->screen->display_temp_read(value);

                if (value != ERROR_TEMP) {
                    if (this->meas_temp_deg != value) {
                        this->meas_temp_deg = value;
                        if (this->mqtt_temp_period == NULL) {
                            this->mqtt_temp_period = new Period(STAB_TEMP_PERIOD_MS, this->loop_time_ms);
                        } else {
                            this->mqtt_temp_period->reset();
                        }
                    }
                    if (this->temp_error == 0) {
                        this->signal_temp_error(false);   // sortie d'erreur : capteur rétabli
                    }
                    this->temp_error = MAX_TEMP_ERROR;
                } else if (this->temp_error) {
                    if (--this->temp_error == 0) {
                        this->signal_temp_error(true);    // entrée en erreur : capteur HS
                    }
                }
            }

            if (this->mqtt_temp_period) {
                if (this->mqtt_temp_period->loop()) {
                    this->send_mqtt_temp();
                    delete this->mqtt_temp_period;
                    this->mqtt_temp_period = NULL;
                }
            }

            // Régulation : uniquement si le capteur est valide (temp_error > 0).
            if (this->temp_error) {

                // PID
                this->regulator->Compute();
                ulong elapsed_ms = millis() - this->window_start_ms;
                if (elapsed_ms > REGUL_PERIOD_MS) {
                    this->window_start_ms += elapsed_ms;
                }
                byte command = (this->out_command_ms > elapsed_ms) ? HIGH : LOW;
                this->set_heat_relay(command);
            } else {

                // Capteur HS : plus de régulation, chauffe coupée par sécurité
                // (mais la lecture ci-dessus continue → reprise auto si le capteur revient).
                this->set_heat_relay(LOW);
            }

        } else {
            // Radiateur éteint : on coupe la commande de chauffe par sécurité
            // (sinon le relais resterait figé dans son dernier état), puis on
            // bascule en basse consommation jusqu'à l'appui sur PWR.
            this->set_heat_relay(LOW);
            this->enter_low_power();
            // Réveil par BUTTON_PWR → rallumage.
            this->set_power_state(true);
            JsonDocument doc;
            this->get_mqtt_power(doc);
            this->send_mqtt("power", doc);
        }
        // MQTT loop
        this->mqtt->loop();
    }
}
