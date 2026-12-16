#ifndef __MQTT__
#define __MQTT__

#include <WiFi.h>
#include <MQTT.h>
#include "globals.h"


typedef void (*mqtt_on_message_callback)(void* context, String& sub_topic, String& message);

class Mqtt {

public:
    Mqtt(mqtt_on_message_callback on_message_callback, void* context);
    virtual ~Mqtt(void) {};

private:
    WiFiClient* wifi_client;
    MQTTClient* mqtt;
    mqtt_on_message_callback on_message_callback;
    void* context;
    uint32_t last_try_ms;   // dernière tentative de connexion au broker

private:
    bool check_connection(void);

public:
    void* get_context(void) { return(this->context); }
    mqtt_on_message_callback get_callback(void) { return(this->on_message_callback); }
    String get_topic(String topic);
    bool connected(void) { return(this->mqtt->connected()); }
    // Message vers un topic précis (réponse à l'expéditeur d'une commande)
    bool publish_to(const String& topic, String& message);
    // Événement non sollicité : publié au serveur et à l'appli, sous
    // <topic>/<nom> (warm/salon → warm/server/salon et warm/app/salon),
    // sauf à skip (warm/server ou warm/app) s'il est donné
    bool publish(String& message, const String& skip = "");
    void loop(void);
};

Mqtt* mqtt_create(mqtt_on_message_callback on_message_callback, void* context);
#endif // __MQTT__
