#include <ArduinoJson.h>
#include "globals.h"

DeviceConfig g_config;

static Preferences prefs;

void config_load(void) {

    prefs.begin(NVS_NAMESPACE, true); // read-only
    g_config.hostname       = prefs.getString(NVS_KEY_HOSTNAME, DEFAULT_HOSTNAME);
    g_config.wdt_s          = prefs.getUInt  (NVS_KEY_WDT_S, DEFAULT_WDT_TIMEOUT_S);
    uint wdt_version        = prefs.getUInt  (NVS_KEY_WDT_V, 0);
    g_config.wifi_ssid      = prefs.getString(NVS_KEY_SSID, "");
    g_config.wifi_pass      = prefs.getString(NVS_KEY_PASS, "");
    g_config.mqtt_host      = prefs.getString(NVS_KEY_MQTT_HOST, "");
    g_config.mqtt_port      = prefs.getUInt  (NVS_KEY_MQTT_PORT, 1883);
    g_config.mqtt_user      = prefs.getString(NVS_KEY_MQTT_USER, "");
    g_config.mqtt_pass      = prefs.getString(NVS_KEY_MQTT_PASS, "");
    g_config.mqtt_topic     = prefs.getString(NVS_KEY_MQTT_TOPIC, "");
    g_config.temp_ref       = prefs.getDouble(NVS_KEY_TEMP_REF, DEFAULT_TEMP_REF);
    g_config.temp_eco       = prefs.getDouble(NVS_KEY_TEMP_ECO, DEFAULT_TEMP_ECO);
    g_config.eco_mode       = prefs.getBool  (NVS_KEY_ECO_MODE, false);
    g_config.powered        = prefs.getBool  (NVS_KEY_POWERED, true);
    prefs.end();
    if (wdt_version == 0) {

        // Migration unique : l'ancien défaut passe au nouveau, un choix explicite est gardé
        if (g_config.wdt_s == LEGACY_WDT_TIMEOUT_S) {

            g_config.wdt_s = DEFAULT_WDT_TIMEOUT_S;
        }
        prefs.begin(NVS_NAMESPACE, false);
        prefs.putUInt(NVS_KEY_WDT_S, g_config.wdt_s);
        prefs.putUInt(NVS_KEY_WDT_V, 1);
        prefs.end();
    }
    if (config_topic_reserved(g_config.mqtt_topic)) {

        Serial.println("[Config] Topic de publication réservé ignoré : " + g_config.mqtt_topic);
        g_config.mqtt_topic = "";
    }

    Serial.println("[Config] Loaded from NVS:");
    Serial.println("\tHostname : " + g_config.hostname);
    Serial.print  ("\tWDT (s)  : "); Serial.println(g_config.wdt_s);
    Serial.println("\tSSID     : " + g_config.wifi_ssid);
    Serial.println("\tMQTT     : " + g_config.mqtt_host + ":" + String(g_config.mqtt_port));
    Serial.println("\tTopic pub: " + g_config.mqtt_topic);
    Serial.print  ("\tTemp ref : "); Serial.println(g_config.temp_ref);
    Serial.print  ("\tTemp eco : "); Serial.println(g_config.temp_eco);
    Serial.print  ("\tEco mode : "); Serial.println(g_config.eco_mode);
    Serial.print  ("\tPowered  : "); Serial.println(g_config.powered);
}

void config_save(void) {

    prefs.begin(NVS_NAMESPACE, false); // read-write
    prefs.putString(NVS_KEY_HOSTNAME,    g_config.hostname);
    prefs.putUInt  (NVS_KEY_WDT_S,       g_config.wdt_s);
    prefs.putUInt  (NVS_KEY_WDT_V,       1);
    prefs.putString(NVS_KEY_SSID,        g_config.wifi_ssid);
    prefs.putString(NVS_KEY_PASS,        g_config.wifi_pass);
    prefs.putString(NVS_KEY_MQTT_HOST,   g_config.mqtt_host);
    prefs.putUInt  (NVS_KEY_MQTT_PORT,   g_config.mqtt_port);
    prefs.putString(NVS_KEY_MQTT_USER,   g_config.mqtt_user);
    prefs.putString(NVS_KEY_MQTT_PASS,   g_config.mqtt_pass);
    prefs.putString(NVS_KEY_MQTT_TOPIC,  g_config.mqtt_topic);
    prefs.putDouble(NVS_KEY_TEMP_REF,    g_config.temp_ref);
    prefs.putDouble(NVS_KEY_TEMP_ECO,    g_config.temp_eco);
    prefs.putBool  (NVS_KEY_ECO_MODE,    g_config.eco_mode);
    prefs.putBool  (NVS_KEY_POWERED,     g_config.powered);
    prefs.end();

    Serial.println("[Config] Saved to NVS");
}

bool config_topic_reserved(const String& topic) {

    for (const char* reserved : {MQTT_APP_TOPIC, MQTT_SERVER_TOPIC}) {

        if ((topic == reserved) || topic.startsWith(String(reserved) + '/')) {

            return true;
        }
    }
    return (topic.indexOf('+') >= 0) || (topic.indexOf('#') >= 0);
}

bool config_update_from_json(const String& json, String& error) {

    JsonDocument doc;
    if (deserializeJson(doc, json)) {

        error = "JSON invalide";
        return false;
    }
    // Vérifié avant toute modification : rien n'est appliqué en cas de refus
    if (doc.containsKey("mqtt_topic") && config_topic_reserved(doc["mqtt_topic"].as<String>())) {

        error = "Topic de publication refusé (" MQTT_APP_TOPIC " et " MQTT_SERVER_TOPIC " réservés, pas de + ni #)";
        return false;
    }
    if (doc.containsKey("wifi_ssid")) {

        // SSID vide autorisé : WiFi coupé (configuration via BLE uniquement)
        g_config.wifi_ssid = doc["wifi_ssid"].as<String>();
        Serial.println("SSID: " + g_config.wifi_ssid);
    }
    // Mots de passe : modifiés uniquement s'ils sont fournis non vides
    if (doc.containsKey("wifi_pass") && !doc["wifi_pass"].as<String>().isEmpty()) {

        g_config.wifi_pass = doc["wifi_pass"].as<String>();
    }
    if (doc.containsKey("hostname") && !doc["hostname"].as<String>().isEmpty()) {

        g_config.hostname = doc["hostname"].as<String>();
        Serial.println("Host name: " + g_config.hostname);
    }
    if (doc.containsKey("wdt_s")) {

        uint value = doc["wdt_s"].as<uint>();
        if (value >= 3 && value <= 300) {

            g_config.wdt_s = value;
        }
        Serial.println("WDT(s): " + String(g_config.wdt_s));
    }
    if (doc.containsKey("mqtt_host")) {

        g_config.mqtt_host = doc["mqtt_host"].as<String>();
        Serial.println("MQTT host: " + g_config.mqtt_host);
    }
    if (doc.containsKey("mqtt_port")) {

        uint value = doc["mqtt_port"].as<uint>();
        if (value > 0 && value < 65536) {

            g_config.mqtt_port = value;
        }
    }
    if (doc.containsKey("mqtt_user")) {

        g_config.mqtt_user = doc["mqtt_user"].as<String>();
    }
    if (doc.containsKey("mqtt_pass") && !doc["mqtt_pass"].as<String>().isEmpty()) {

        g_config.mqtt_pass = doc["mqtt_pass"].as<String>();
    }
    if (doc.containsKey("mqtt_topic")) {

        g_config.mqtt_topic = doc["mqtt_topic"].as<String>();
    }
    return true;
}

void config_to_json(JsonDocument& document) {

    document["hostname"]   = g_config.hostname;
    document["wdt_s"]      = g_config.wdt_s;
    document["wifi_ssid"]  = g_config.wifi_ssid;
    document["mqtt_host"]  = g_config.mqtt_host;
    document["mqtt_port"]  = g_config.mqtt_port;
    document["mqtt_user"]  = g_config.mqtt_user;
    document["mqtt_topic"] = g_config.mqtt_topic;
}

void config_reset(void) {

    prefs.begin(NVS_NAMESPACE, false);
    prefs.clear();
    prefs.end();

    Serial.println("[Config] NVS cleared — rebooting...");
    delay(500);
    ESP.restart();
}
