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


class Radiator {

public:
    Radiator(uint loop_time_ms);
    virtual ~Radiator(void) {};

private:
    double meas_temp_deg;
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

private:
    bool refresh_power_state(bool power_button_state, bool button_state_changed);
    void enter_low_power(void);   // light sleep ESP32, réveil sur BUTTON_PWR
    void signal_temp_error(bool in_error);   // écran + MQTT à l'entrée/sortie d'erreur capteur
    void set_heat_relay(byte state);   // commande relais + écran + MQTT à chaque changement

public:
    void get_mqtt_power(JsonDocument& document);
    void get_mqtt_temp(JsonDocument& document);
    bool send_mqtt(String action, JsonDocument& document);
    bool send_mqtt_temp(void);
    Temp* get_temp(void) { return temp; }
    void set_power_state(bool powered);
    void update_temp_display(void);   // resynchronise écran (consigne + ECO) après changement externe
    void loop(void);
};
#endif // __RADIAT__
