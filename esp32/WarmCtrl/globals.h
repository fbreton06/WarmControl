#ifndef __GLOBALS__
#define __GLOBALS__

#include <Arduino.h>
#include <assert.h>
#include <Preferences.h>

/*

 USE Arduino card: ESP32 WROOM DA Module

*/
#define DEBUG_EMUL          1
#define DEBUG_PID_TRACE     0
#define DEBUG_TRACE         1

#define VERSION "V2.0.0"

// Identifiant unique de ce device (modifiable via portail web)
#define DEFAULT_HOSTNAME  "warm_test"       // <HOSTNAME>.local


// Nom du point d'accès en mode AP (fallback)
#define AP_SSID           "WarmTestConfig"
#define AP_PASSWORD       ""           // Réseau ouvert en mode config
#define AP_IP             "192.168.4.40"

// Durée max d'attente WiFi avant bascule AP (ms)
#define WIFI_CONNECT_TIMEOUT_MS  10000

// Surveillance de connectivité par ping
#define PING_INTERVAL_S          30               // Ping toutes les 30 secondes
#define PING_TIMEOUT_MS          3000             // Timeout d'un ping (ms)
#define PING_COUNT               1                // Un seul ping par cycle
#define WIFI_LOSS_FALLBACK_S     100              // Bascule AP après 100 s sans réponse ping

// Watchdog par défaut (secondes) — écrasé par NVS si configuré
#define DEFAULT_WDT_TIMEOUT_S    5

// Températures par défaut — écrasées par NVS si configurées
#define DEFAULT_TEMP_REF   19.0
#define DEFAULT_TEMP_ECO   17.0

// MACRO
#define ARRAY_SIZE(x) (sizeof(x)/sizeof(x[0]))
#define BIT(x)        (1UL << (x))

typedef unsigned char byte;

// -------------------------------------------------------
//  NVS — clés de stockage persistant
// -------------------------------------------------------
#define NVS_NAMESPACE       "esp32cfg"
#define NVS_KEY_HOSTNAME    "hostname"
#define NVS_KEY_WDT_S       "wdt_s"
#define NVS_KEY_SSID        "wifi_ssid"
#define NVS_KEY_PASS        "wifi_pass"
#define NVS_KEY_MQTT_HOST   "mqtt_host"
#define NVS_KEY_MQTT_PORT   "mqtt_port"
#define NVS_KEY_MQTT_USER   "mqtt_user"
#define NVS_KEY_MQTT_PASS   "mqtt_pass"
#define NVS_KEY_MQTT_TOPIC  "mqtt_topic"
#define NVS_KEY_TEMP_REF    "temp_ref"
#define NVS_KEY_TEMP_ECO    "temp_eco"
#define NVS_KEY_ECO_MODE    "eco_mode"
#define NVS_KEY_POWERED     "powered"

// -------------------------------------------------------
//  Config runtime chargée depuis NVS au démarrage
// -------------------------------------------------------
struct DeviceConfig {

    /* Global network settings */
    String  hostname; // Used as MQTT Id and as sub topic root 
    uint    wdt_s;
    /* WIFI AD HOC settings */
    String  wifi_ssid;
    String  wifi_pass;
    /* MQTT settings */
    String  mqtt_host;
    uint    mqtt_port;
    String  mqtt_user;
    String  mqtt_pass;
    String  mqtt_topic; // Used as MQTT pub topic target
    /* APP settings */
    double  temp_ref;
    double  temp_eco;
    bool    eco_mode;   // dernier état du mode éco, sauvegardé à l'extinction
    bool    powered;    // dernier état marche/arrêt, restauré après coupure secteur
};

extern DeviceConfig g_config;

void config_load(void);
void config_save(void);
void config_reset(void);

// -------------------------------------------------------
//  OTA / Web portal
// -------------------------------------------------------
void webportal_setup(bool ap_mode);
void webportal_loop(void);

// -------------------------------------------------------
//  WIFI
// -------------------------------------------------------
String wifi_get_ip_address(void);
bool wifi_setup(void);
bool wifi_loop(void); // returns true when the device is in STA mode (app should run)
uint32_t wifi_ping_elapsed_s(void);
void wifi_reset_ping_watchdog(void); // réarme les horodatages après un light sleep

#endif // __GLOBALS__
