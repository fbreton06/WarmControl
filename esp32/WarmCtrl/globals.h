#ifndef __GLOBALS__
#define __GLOBALS__

#include <Arduino.h>
#include <assert.h>
#include <Preferences.h>
#include <ArduinoJson.h>

/*

 USE Arduino card: ESP32 WROOM DA Module (AZ-Delivery D1 Mini ESP32)
     Partition Scheme: Minimal SPIFFS (1.9MB APP with OTA) — requis par la pile BLE

*/
#define DEBUG_EMUL          0
#define DEBUG_PID_TRACE     0
#define DEBUG_TRACE         0

#define VERSION "V3.0.5"

// Identifiant unique de ce device (modifiable via BLE ou portail web)
#define DEFAULT_HOSTNAME  "warmctrl"       // Nom BLE, client MQTT et <HOSTNAME>.local
// Topics MQTT fixes de l'appli et du serveur : les événements non sollicités
// leur sont publiés sous <topic>/<nom> (warm/salon → warm/server/salon et
// warm/app/salon), et ils ne peuvent pas servir de
// topic de publication à un module (cf. MQTT.md)
#define MQTT_APP_TOPIC    "warm/app"
#define MQTT_SERVER_TOPIC "warm/server"

// WiFi non connecté : une nouvelle tentative au plus toutes les N ms
#define WIFI_RETRY_MS            30000

// Reconnexion au broker MQTT : une tentative au plus toutes les N ms
#define MQTT_RETRY_MS            5000

// Watchdog par défaut (secondes) — écrasé par NVS si configuré.
// L'ancien défaut (5 s), enregistré en NVS à chaque sauvegarde de la config,
// est remplacé une fois au démarrage (NVS_KEY_WDT_V) : trop court quand le
// WiFi, qui partage la radio avec le Bluetooth, ralentit une réponse du portail.
#define DEFAULT_WDT_TIMEOUT_S    15
#define LEGACY_WDT_TIMEOUT_S     5

// Températures par défaut — écrasées par NVS si configurées
#define DEFAULT_TEMP_REF   19.0
#define DEFAULT_TEMP_ECO   17.0

// Délai entre la dernière modification d'une consigne et sa sauvegarde en NVS
// (limite l'usure de la flash pendant les appuis répétés inc/dec)
#define ORDER_SAVE_DELAY_MS 10000

// -------------------------------------------------------
//  Service BLE (toujours actif, sauf pendant une mise à jour web) : configuration, état,
//  commandes (mêmes JSON que MQTT) et mise à jour du firmware.
//  Ces UUID sont partagés avec l'appli (warm_ctrl_app/lib/ble_service.dart).
// -------------------------------------------------------
#define BLE_SERVICE_UUID         "6e1d1001-8b4f-4c1a-9a3e-b3d1c0ffee02"
#define BLE_CHAR_CONFIG_UUID     "6e1d1002-8b4f-4c1a-9a3e-b3d1c0ffee02" // R/W    : config JSON
#define BLE_CHAR_STATE_UUID      "6e1d1003-8b4f-4c1a-9a3e-b3d1c0ffee02" // notify : état JSON
#define BLE_CHAR_COMMAND_UUID    "6e1d1004-8b4f-4c1a-9a3e-b3d1c0ffee02" // W      : commande JSON
#define BLE_CHAR_STATUS_UUID     "6e1d1005-8b4f-4c1a-9a3e-b3d1c0ffee02" // notify : résultat
#define BLE_CHAR_OTA_UUID        "6e1d1006-8b4f-4c1a-9a3e-b3d1c0ffee02" // W      : image firmware
#define BLE_RESTART_DELAY_MS     2000   // Laisse à l'appli le temps de recevoir STATUS
#define OTA_WEB_TIMEOUT_MS       20000  // Envoi web du firmware : pause max. du flux
#define BLE_MSG_MAX_LEN          512    // Taille max d'un JSON reçu (config ou commande)
#define BLE_QUEUE_LEN            8      // Messages en attente de traitement par loop()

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
#define NVS_KEY_WDT_V       "wdt_v"   // 1 : wdt_s n'est plus l'ancien défaut implicite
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
    String  hostname; // Used as BLE name, MQTT client Id and <hostname>.local
    uint    wdt_s;
    /* WIFI settings */
    String  wifi_ssid;
    String  wifi_pass;
    /* MQTT settings */
    String  mqtt_host;
    uint    mqtt_port;
    String  mqtt_user;
    String  mqtt_pass;
    String  mqtt_topic; // topic du module : source de ses messages, commandes reçues sous <mqtt_topic>/…
    /* APP settings */
    double  temp_ref;
    double  temp_eco;
    bool    eco_mode;   // dernier mode éco (sauvegardé avec les consignes)
    bool    powered;    // dernier état marche/arrêt, restauré après coupure secteur
};

extern DeviceConfig g_config;

void config_load(void);
void config_save(void);
void config_reset(void);
// Applique les paramètres réseau/système d'un JSON (BLE ou portail web) à
// g_config, sans sauvegarder. Les mots de passe vides sont ignorés.
// Retourne false (et error), sans rien modifier, si le JSON est invalide ou
// le topic de publication refusé.
bool config_update_from_json(const String& json, String& error);
// Topic de publication refusé : warm/app, warm/server (ou en dessous), jokers
bool config_topic_reserved(const String& topic);
void config_to_json(JsonDocument& document); // sans les mots de passe

// -------------------------------------------------------
//  Application : commandes et état, partagés par MQTT, BLE et portail web
// -------------------------------------------------------
// Exécute une commande JSON ({"command": ...}, cf. MQTT.md) ; result reçoit
// un message lisible. Retourne false si la commande est refusée.
typedef bool (*app_command_callback)(void* context, JsonDocument& command, String& result);
// Remplit document avec l'état courant de l'application.
typedef void (*app_state_callback)(void* context, JsonDocument& document);

// -------------------------------------------------------
//  BLE
// -------------------------------------------------------
void ble_setup(app_command_callback on_command, app_state_callback get_state, void* context);
void ble_loop(void);           // traite les messages BLE reçus (appelé depuis loop())
void ble_publish_state(void);  // notifie l'état courant aux clients abonnés
void ble_suspend(void);        // déconnexion + arrêt de l'annonce (radio libre pour le WiFi)
void ble_resume(void);         // reprise de l'annonce

// -------------------------------------------------------
//  OTA / Web portal
// -------------------------------------------------------
void webportal_set_app(app_command_callback on_command, app_state_callback get_state, void* context);
void webportal_setup(void);
void webportal_loop(void);

// -------------------------------------------------------
//  WIFI
// -------------------------------------------------------
String wifi_get_ip_address(void);   // "" si le WiFi n'est pas connecté
bool wifi_is_connected(void);
// État du WiFi tel que publié dans l'état du module (champ "wifi")
enum WifiLink { WIFI_LINK_OFF, WIFI_LINK_CONNECTING, WIFI_LINK_CONNECTED };
WifiLink wifi_get_link(void);
const char* wifi_link_name(WifiLink link);   // "off", "connecting", "connected"
void wifi_setup(void);
void wifi_loop(void);

#endif // __GLOBALS__
