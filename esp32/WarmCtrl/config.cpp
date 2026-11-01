#include "globals.h"

DeviceConfig g_config;

static Preferences prefs;

void config_load(void) {

    prefs.begin(NVS_NAMESPACE, true); // read-only
    g_config.hostname       = prefs.getString(NVS_KEY_HOSTNAME, DEFAULT_HOSTNAME);
    g_config.wdt_s          = prefs.getUInt  (NVS_KEY_WDT_S, DEFAULT_WDT_TIMEOUT_S);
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

void config_reset(void) {

    prefs.begin(NVS_NAMESPACE, false);
    prefs.clear();
    prefs.end();

    Serial.println("[Config] NVS cleared — rebooting...");
    delay(500);
    ESP.restart();
}
