#include <math.h>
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

// Booléen reçu en JSON : bool natif, ou chaîne/nombre ("false"/"0" → faux)
static bool json_to_bool(JsonVariant value) {

    String text = value.as<String>();
    text.toLowerCase();
    return !((text == "false") || (text == "0"));
}

// Commandes communes à MQTT, BLE et au portail web (cf. MQTT.md)
static bool app_command(void* context, JsonDocument& document, String& result) {

    Radiator* radiator = (Radiator*)context;
    String command = document["command"].as<String>();
    Serial.println("Command := " + command);

    if ((command == "power") && document.containsKey("state")) {

        bool powered = json_to_bool(document["state"]);
        Serial.println(String("power := ") + (powered ? "on" : "off"));
        bool changed = (powered != radiator->is_powered());
        radiator->set_power_state(powered);
        if (changed) {

            // Comme au bouton PWR : le serveur et l'appli en sont informés
            JsonDocument doc;
            radiator->get_mqtt_power(doc);
            radiator->send_mqtt("power", doc);
        }
        result = powered ? "Radiateur allumé" : "Radiateur éteint";

    } else if ((command == "temp") && document.containsKey("eco")) {

        // "order" facultatif : sans lui, seul le mode éco change (consignes conservées)
        radiator->get_temp()->set_eco_mode(json_to_bool(document["eco"]));
        if (document.containsKey("order")) {

            double value = document["order"].as<double>();
            Serial.println("temp := " + String(value, 2));
            radiator->get_temp()->set_value(value);
            result = "Consigne appliquée";
        } else {

            result = "Mode éco appliqué";
        }
        radiator->update_temp_display();   // reflète aussitôt consigne + ECO à l'écran
        radiator->notify_temp();           // comme aux boutons : serveur et appli informés

    } else if ((command == "orders") && document.containsKey("order") && document.containsKey("order_eco")) {

        radiator->get_temp()->set_orders(document["order"].as<double>(), document["order_eco"].as<double>());
        Serial.println("orders := " + String(radiator->get_temp()->get_ref_deg(), 2) +
                       " / " + String(radiator->get_temp()->get_eco_deg(), 2));
        radiator->update_temp_display();
        radiator->notify_temp();
        result = "Consignes appliquées";

    } else if (command == "ping") {

        result = VERSION;

    } else if (command == "info") {

        result = "OK";

    } else if (command == "reboot") {

        Serial.println("Force remote REBOOT");
        radiator->schedule_reboot();
        result = "Redémarrage…";

    } else {

        result = "Commande non supportée : " + command;
        return false;
    }
    return true;
}

static void app_state(void* context, JsonDocument& document) {

    ((Radiator*)context)->get_state(document);
}

// Commande reçue sous <mqtt_topic>[/<commande>] : la commande est le champ
// "command" ou, à défaut, le sous-topic. La réponse part à l'expéditeur, sous
// <source>/<commande> (warm/server si le JSON n'a pas de "source"), avec son
// "id" s'il en a un.
static void on_message(void* context, String& sub_topic, String& message) {

    JsonDocument document;
    if (message.length() && deserializeJson(document, message)) {

        Serial.println("MQTT unexpected message: " + message);
        return;
    }
    // Une réponse ou un événement (champ "action") n'est pas une commande
    if (!document.containsKey("command") && !document.containsKey("action") && (sub_topic != "")) {

        document["command"] = sub_topic;
    }
    String command = document["command"] | "";
    if (command == "") {

        Serial.println("MQTT unsupported message: " + message);
        return;
    }
    String source = document["source"] | MQTT_SERVER_TOPIC;
    if ((source == g_config.mqtt_topic) || source.startsWith(g_config.mqtt_topic + "/")) {

        Serial.println("MQTT source refusée (boucle) : " + source);
        return;
    }

    Radiator* radiator = (Radiator*)context;
    String result;
    radiator->set_command_origin(source);   // il a déjà la réponse : pas d'événement temp en double
    bool ok = app_command(context, document, result);
    radiator->set_command_origin("");
    if (!ok) {

        Serial.println("MQTT " + result);
    }
    JsonDocument doc;
    if (ok && (command == "ping")) {

        doc["version"] = String(VERSION);
    } else {

        radiator->get_state(doc);   // état après la commande (dont version et consignes)
    }
    doc["ok"]      = ok;
    doc["message"] = result;
    // "id" renvoyé tel quel : l'expéditeur y reconnaît la réponse à sa commande
    if (!document["id"].isNull()) {

        doc["id"] = document["id"];
    }
    radiator->send_mqtt_to(source, command, doc);
}

Radiator::Radiator(uint loop_time_ms) {

    // Le portail web (démarré par wifi_setup) partage les commandes de l'application
    webportal_set_app(app_command, app_state, this);
    wifi_setup();
    Serial.println("[Setup] Radiator — working...");

    this->loop_time_ms = loop_time_ms;
    this->reboot_at_ms = 0;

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
    this->meas_valid     = false;   // ni annoncée ni régulée avant la première lecture
    this->out_command_ms = 0;
    this->pid_temp_deg   = this->temp->get_value();
    this->regulator     = new PID(&this->meas_temp_deg, &this->out_command_ms, &this->pid_temp_deg,
                                  2, 5, 1, DIRECT);
    this->window_start_ms = millis();
    this->regulator->SetOutputLimits(0, REGUL_PERIOD_MS);
    this->regulator->SetMode(AUTOMATIC);

    // Sauvegarde différée des consignes
    this->seen_ref_deg    = this->temp->get_ref_deg();
    this->seen_eco_deg    = this->temp->get_eco_deg();
    this->seen_eco_mode   = this->temp->get_eco_mode();
    this->order_change_ms = millis();

    this->seen_wifi_link = wifi_get_link();
    this->seen_mqtt_link = false;

    // BLE en dernier : les commandes reçues trouvent l'application prête
    ble_setup(app_command, app_state, this);
}

void Radiator::get_state(JsonDocument& document) {

    document["version"]   = VERSION;
    document["hostname"]  = g_config.hostname;
    document["ip"]        = wifi_get_ip_address();
    document["wifi"]      = wifi_link_name(wifi_get_link());
    document["mqtt"]      = this->mqtt->connected();
    document["topic"]     = g_config.mqtt_topic;   // adresse MQTT du module (appli)
    document["power"]     = this->powered;
    document["eco"]       = this->temp->get_eco_mode();
    document["order"]     = this->temp->get_ref_deg();   // consigne normale
    document["order_eco"] = this->temp->get_eco_deg();   // consigne éco
    if (this->meas_valid) {
        document["measure"] = this->meas_temp_deg;
    } else {
        document["measure"] = nullptr;   // pas encore de lecture depuis le démarrage
    }
    document["heat"]      = (this->io_out_command == HIGH);
    document["error"]     = (this->temp_error == 0);
}

void Radiator::save_orders(void) {

    g_config.temp_ref = this->temp->get_ref_deg();
    g_config.temp_eco = this->temp->get_eco_deg();
    g_config.eco_mode = this->temp->get_eco_mode();
    config_save();
}

void Radiator::check_orders_save(void) {

    // Sauvegarde automatique des consignes et du mode éco en NVS, quelle que
    // soit l'origine du changement (boutons, MQTT, BLE, web), ORDER_SAVE_DELAY_MS
    // après la dernière modification.
    double ref_deg = this->temp->get_ref_deg();
    double eco_deg = this->temp->get_eco_deg();
    bool eco_mode  = this->temp->get_eco_mode();

    if ((ref_deg != this->seen_ref_deg) || (eco_deg != this->seen_eco_deg) || (eco_mode != this->seen_eco_mode)) {

        this->seen_ref_deg    = ref_deg;
        this->seen_eco_deg    = eco_deg;
        this->seen_eco_mode   = eco_mode;
        this->order_change_ms = millis();
    }
    if (((ref_deg != g_config.temp_ref) || (eco_deg != g_config.temp_eco) || (eco_mode != g_config.eco_mode)) &&
        ((millis() - this->order_change_ms) >= ORDER_SAVE_DELAY_MS)) {

        this->save_orders();
        Serial.println("[Orders] Consignes sauvegardées en NVS");
    }
}

void Radiator::set_power_state(bool powered) {

    bool state_changed = (this->powered != powered);
    this->powered = powered;

    // Persistance NVS uniquement sur un vrai changement marche/arrêt (sinon cette
    // fonction, aussi appelée pour redessiner la vue, écrirait à chaque appui).
    // On mémorise l'état pour le restaurer après coupure secteur, ainsi que les
    // consignes et le mode éco à l'extinction.
    if (state_changed) {
        g_config.powered = powered;
        if (!powered) {
            this->save_orders();
        } else {
            config_save();
        }
    }

    if (this->powered) {
        if (this->screen->init()) {
            this->screen->display_eco(this->temp->get_eco_mode());   // sync flag ECO avec l'état réel
            this->screen->display_temp_read(this->displayed_temp());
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
        this->screen->display_temp_read(this->displayed_temp());
    }
}

double Radiator::displayed_temp(void) {

    return this->meas_valid ? this->meas_temp_deg : ERROR_TEMP;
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

void Radiator::add_mqtt_header(String action, JsonDocument& document) {

    document["action"] = action;
    document["source"] = g_config.mqtt_topic;   // adresse du module, pour lui répondre
    document["name"]   = g_config.hostname;
}

bool Radiator::send_mqtt(String action, JsonDocument& document, const String& skip) {

    String message;
    this->add_mqtt_header(action, document);
    serializeJson(document, message);
    // Tout changement publié en MQTT est aussi notifié aux clients BLE
    ble_publish_state();
    return this->mqtt->publish(message, skip);
}

void Radiator::notify_temp(void) {

    // Consigne / mode éco changés par une commande (MQTT, BLE, web) : événement temp
    // pour les autres clients ; l'expéditeur MQTT, lui, a la réponse avec l'état complet
    JsonDocument doc;
    this->get_mqtt_temp(doc);
    this->send_mqtt("temp", doc, this->command_origin);
}

bool Radiator::send_mqtt_to(const String& destination, String action, JsonDocument& document) {

    String message;
    this->add_mqtt_header(action, document);
    serializeJson(document, message);
    return this->mqtt->publish_to(destination + '/' + action, message);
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

    // Réseau : portail web et messages BLE. La régulation tourne quel que soit
    // l'état du WiFi (plus de pause en mode AP).
    wifi_loop();
    ble_loop();
    // Perte ou reprise du WiFi : l'appli en est informée tout de suite
    WifiLink wifi_link = wifi_get_link();
    if (wifi_link != this->seen_wifi_link) {

        this->seen_wifi_link = wifi_link;
        ble_publish_state();
    }
    if (this->mqtt->connected() != this->seen_mqtt_link) {

        this->seen_mqtt_link = this->mqtt->connected();
        ble_publish_state();
        if (this->seen_mqtt_link) {

            // Annonce au serveur et à l'appli (qui apprend ainsi le topic du module)
            JsonDocument doc;
            doc["version"] = VERSION;
            doc["power"]   = this->powered;
            this->send_mqtt("online", doc);
        }
    }
    if (this->reboot_at_ms && (int32_t)(millis() - this->reboot_at_ms) >= 0) {

        ESP.restart();
    }

    {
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
                            this->screen->display_temp_read(this->displayed_temp());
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

            this->check_orders_save();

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
                    if (!this->meas_valid || this->meas_temp_deg != value) {
                        this->meas_valid    = true;   // première lecture : publiée même à 0 °C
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

            // Régulation : uniquement si le capteur est valide (temp_error > 0) et
            // déjà lu (sinon le PID partirait d'une mesure fictive à 0 °C : relais
            // forcé et terme intégral saturé au démarrage).
            if (this->temp_error && this->meas_valid) {

                // PID
                this->regulator->Compute();
                ulong elapsed_ms = millis() - this->window_start_ms;
                if (elapsed_ms > REGUL_PERIOD_MS) {
                    this->window_start_ms += elapsed_ms;
                }
                byte command = (this->out_command_ms > elapsed_ms) ? HIGH : LOW;
                this->set_heat_relay(command);
            } else {

                // Capteur HS ou pas encore lu : plus de régulation, chauffe coupée par sécurité
                // (mais la lecture ci-dessus continue → reprise auto si le capteur revient).
                this->set_heat_relay(LOW);
            }

        } else {
            // Radiateur éteint : chauffe coupée par sécurité (sinon le relais
            // resterait figé dans son dernier état) et écran éteint. Le module
            // reste joignable (WiFi, MQTT, Bluetooth, web) pour être rallumé
            // depuis l'appli ou le portail, ou par le bouton PWR.
            this->set_heat_relay(LOW);
            // Consignes / mode éco changés à l'arrêt (MQTT, BLE, web) : sauvegardés aussi,
            // sinon perdus à la prochaine coupure secteur
            this->check_orders_save();
        }
        // MQTT loop
        this->mqtt->loop();
    }
}
