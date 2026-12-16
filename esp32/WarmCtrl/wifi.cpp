#include <WiFi.h>
#include <ESPmDNS.h>
#include "globals.h"

// -------------------------------------------------------
//  WiFi : MQTT (statistiques + commandes) et portail web.
//  Plus de mode AP : sans SSID, le WiFi est coupé et la configuration se
//  fait en Bluetooth. Avec un SSID, la connexion n'est jamais abandonnée :
//  tant qu'elle n'aboutit pas, une nouvelle tentative est lancée toutes les
//  WIFI_RETRY_MS, sans bloquer la régulation.
// -------------------------------------------------------
static bool     sta_enabled     = false;   // SSID configuré : mode STA actif
static bool     services_ready  = false;   // mDNS + portail démarrés (1re connexion)
static bool     was_connected   = false;
static uint32_t last_attempt_ms = 0;

static const char* status_name(wl_status_t status) {

    switch (status) {
        case WL_NO_SSID_AVAIL:  return "reseau introuvable";
        case WL_CONNECT_FAILED: return "connexion refusee (mot de passe ?)";
        case WL_CONNECTION_LOST: return "connexion perdue";
        case WL_DISCONNECTED:   return "deconnecte";
        case WL_IDLE_STATUS:    return "en attente";
        default:                return "inconnu";
    }
}

static void start_attempt(void) {

    Serial.println("[WiFi] Connecting to: " + g_config.wifi_ssid);
    WiFi.begin(g_config.wifi_ssid.c_str(), g_config.wifi_pass.c_str());
    last_attempt_ms = millis();
}

// Appelé à chaque connexion (première ou reconnexion)
static void on_connected(void) {

    Serial.printf("[WiFi] Connected: %s (RSSI %d dBm)\n",
                  WiFi.localIP().toString().c_str(), WiFi.RSSI());
    if (!services_ready) {

        services_ready = true;
        if (MDNS.begin(g_config.hostname.c_str())) {

            Serial.println("[WiFi] mDNS: " + g_config.hostname + ".local");
        }
        webportal_setup();
        Serial.println("[WiFi] WebPortal for STA done");
    }
}

// -------------------------------------------------------
//  API
// -------------------------------------------------------
void wifi_setup(void) {

    if (g_config.wifi_ssid.isEmpty()) {

        Serial.println("[WiFi] No SSID configured → WiFi off (config via BLE)");
        WiFi.mode(WIFI_OFF);
        return;
    }
    sta_enabled = true;
    WiFi.mode(WIFI_STA);
    WiFi.setHostname(g_config.hostname.c_str());
    WiFi.setAutoReconnect(true);    // reconnexion automatique après une coupure
    start_attempt();
}

bool wifi_is_connected(void) {

    return sta_enabled && (WiFi.status() == WL_CONNECTED);
}

WifiLink wifi_get_link(void) {

    if (!sta_enabled) {

        return WIFI_LINK_OFF;          // pas de SSID : WiFi coupé
    }
    return (WiFi.status() == WL_CONNECTED) ? WIFI_LINK_CONNECTED : WIFI_LINK_CONNECTING;
}

const char* wifi_link_name(WifiLink link) {

    switch (link) {
        case WIFI_LINK_CONNECTED:  return "connected";
        case WIFI_LINK_CONNECTING: return "connecting";
        default:                   return "off";
    }
}

String wifi_get_ip_address(void) {

    return wifi_is_connected() ? WiFi.localIP().toString() : String("");
}

void wifi_loop(void) {

    if (!sta_enabled) {

        return;
    }
    wl_status_t status = WiFi.status();
    if (status == WL_CONNECTED) {

        if (!was_connected) {

            was_connected = true;
            on_connected();
        }
        // Après une coupure, setAutoReconnect a WIFI_RETRY_MS pour agir seul
        last_attempt_ms = millis();
        webportal_loop();
        return;
    }
    if (was_connected) {

        was_connected = false;
        Serial.printf("[WiFi] Lost: %s\n", status_name(status));
    }
    if (millis() - last_attempt_ms >= WIFI_RETRY_MS) {

        Serial.printf("[WiFi] Not connected (%s) → retry\n", status_name(status));
        WiFi.disconnect();
        start_attempt();
    }
}
