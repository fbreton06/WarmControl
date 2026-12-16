#include "mqtt.h"

static Mqtt* mqtt;

static void on_message(String &topic, String &message) {

    String sub_topic = mqtt->get_topic(topic);
    #if DEBUG_TRACE
    Serial.print("MQTT RX(");
    Serial.print(sub_topic);
    Serial.print("): ");
    Serial.println(message);
    #endif
    mqtt_on_message_callback on_message_callback = mqtt->get_callback();
    if (on_message_callback) {

        if (sub_topic != "#") {

            on_message_callback(mqtt->get_context(), sub_topic, message);
        } else {

            Serial.println("Topic: '" + topic + "' ignored!");
        }
    }
}

Mqtt::Mqtt(mqtt_on_message_callback on_message_callback, void* context) {

    this->on_message_callback = on_message_callback;
    this->context = context;
    this->last_try_ms = 0;
    this->wifi_client = new WiFiClient();
    this->mqtt = new MQTTClient(768);   // réponse avec l'état complet : bien plus que les 128 octets par défaut
    // Initialisation du MQTT
    this->mqtt->begin(g_config.mqtt_host.c_str(), g_config.mqtt_port, *this->wifi_client);
    this->mqtt->onMessage(on_message);
}

String Mqtt::get_topic(String topic) {

    // Commandes reçues sous le topic du module : <mqtt_topic>[/<commande>]
    String result = "#";
    if (topic == g_config.mqtt_topic) {

        result = "";
    } else if (topic.startsWith(g_config.mqtt_topic + "/")) {

        result = topic.substring(g_config.mqtt_topic.length() + 1, topic.length()) ;
    }
    return result;
}

bool Mqtt::check_connection(void) {

    // Tentative de (re)connexion seulement si le WiFi est connecté et le broker
    // configuré, et au plus toutes les MQTT_RETRY_MS : connect() est bloquant et
    // la régulation ne doit pas en pâtir quand le broker est injoignable.
    if (!this->mqtt->connected() && wifi_is_connected() && !g_config.mqtt_host.isEmpty() &&
        (!this->last_try_ms || (millis() - this->last_try_ms) >= MQTT_RETRY_MS)) {

        this->last_try_ms = millis();
        // Broker connection (or reconnection)
        if (this->mqtt->connect(g_config.hostname.c_str(), g_config.mqtt_user.c_str(), g_config.mqtt_pass.c_str())) {

            if (g_config.mqtt_topic != "") {

                this->mqtt->subscribe(g_config.mqtt_topic + "/#");
            }
            Serial.println("MQTT connected");
        }
    }
    return this->mqtt->connected();
}

bool Mqtt::publish_to(const String& topic, String& message) {

    // Sans topic de publication, le module n'a pas d'adresse (source) : muet
    if (!this->check_connection() || (g_config.mqtt_topic == "")) {

        return false;
    }
    bool done = this->mqtt->publish(topic.c_str(), message.c_str(), false, 0);
    #if DEBUG_TRACE
    Serial.print("MQTT TX(");
    Serial.print(topic);
    Serial.print("): ");
    Serial.println(message);
    #endif
    return done;
}

bool Mqtt::publish(String& message, const String& skip) {

    // Nom du module : son topic sans le premier niveau (warm/salon → salon)
    int slash = g_config.mqtt_topic.indexOf('/');
    String name = (slash >= 0) ? g_config.mqtt_topic.substring(slash + 1) : g_config.mqtt_topic;
    bool to_server = (skip == MQTT_SERVER_TOPIC) || this->publish_to(String(MQTT_SERVER_TOPIC) + '/' + name, message);
    bool to_app    = (skip == MQTT_APP_TOPIC)    || this->publish_to(String(MQTT_APP_TOPIC) + '/' + name, message);
    return to_server && to_app;
}

void Mqtt::loop(void) {

    this->mqtt->loop();
    this->check_connection();
}

Mqtt* mqtt_create(mqtt_on_message_callback on_message_callback, void* context) {

    mqtt = new Mqtt(on_message_callback, context);
    return mqtt;
}
