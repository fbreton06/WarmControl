#ifndef __RADIAT__
#define __RADIAT__

#include <PID_v1.h>
#include <ArduinoJson.h>
#include "globals.h"
#include "button.h"
#include "screen.h"
#include "temp.h"
#include "mqtt.h"
#include "period.h"

#define REBOOT_DELAY_MS 2000   // laisse le temps de répondre (BLE, web) avant de redémarrer

class Radiator {

public:
    Radiator(uint loop_time_ms);
    virtual ~Radiator(void) {};

private:
    double meas_temp_deg;
    bool meas_valid;       // une lecture valide a eu lieu depuis le démarrage
    double pid_temp_deg;
    double out_command_ms;
    ulong window_start_ms;
    bool powered;
    byte io_out_command;
    Mqtt* mqtt;
    Temp* temp;
    PID* regulator;
    Screen* screen;
    Period* read_temp_period;
    Period* mqtt_temp_period;
    uint line_speed;
    uint loop_time_ms;
    uint temp_error;
    uint lok_hold_count;   // nb de cycles consécutifs où LOK est maintenu
    uint32_t reboot_at_ms; // redémarrage demandé (commande "reboot"), 0 = aucun
    // Sauvegarde différée des consignes : dernières valeurs vues et date du changement
    double seen_ref_deg;
    double seen_eco_deg;
    bool seen_eco_mode;
    uint32_t order_change_ms;
    String command_origin;     // topic de l'expéditeur MQTT de la commande en cours, "" sinon
    WifiLink seen_wifi_link;   // dernier état WiFi publié en BLE
    bool seen_mqtt_link;       // dernier état MQTT publié en BLE

private:
    bool refresh_power_state(bool power_button_state, bool button_state_changed);
    void signal_temp_error(bool in_error);   // écran + MQTT à l'entrée/sortie d'erreur capteur
    double displayed_temp(void);       // mesure, ou ERROR_TEMP (« -- ») avant la première lecture
    void set_heat_relay(byte state);   // commande relais + écran + MQTT à chaque changement
    void save_orders(void);            // consignes + mode éco → NVS
    void check_orders_save(void);      // sauvegarde différée après un changement de consigne
    void add_mqtt_header(String action, JsonDocument& document);   // action, source, name

public:
    void get_state(JsonDocument& document);   // état pour BLE et portail web
    void schedule_reboot(void) { this->reboot_at_ms = millis() + REBOOT_DELAY_MS; }
    void get_mqtt_power(JsonDocument& document);
    void get_mqtt_temp(JsonDocument& document);
    bool send_mqtt(String action, JsonDocument& document, const String& skip = "");   // événement : serveur + appli (sauf skip)
    void notify_temp(void);   // événement temp après une commande temp / orders
    void set_command_origin(const String& origin) { this->command_origin = origin; }
    bool send_mqtt_to(const String& destination, String action, JsonDocument& document);   // réponse
    bool is_powered(void) { return powered; }
    bool send_mqtt_temp(void);
    Temp* get_temp(void) { return temp; }
    void set_power_state(bool powered);
    void update_temp_display(void);   // resynchronise écran (consigne + ECO) après changement externe
    void loop(void);
};
#endif // __RADIAT__
