#include <BLEDevice.h>
#include <BLEServer.h>
#include <BLE2902.h>
#include <Update.h>
#include "globals.h"

// -------------------------------------------------------
//  Service BLE — configuration, état, commandes et mise à jour
//
//  Actif en permanence, sauf pendant une mise à jour par le portail web.
//  Caractéristiques (UUID dans globals.h) :
//    - CONFIG  (read/write) : lecture = config réseau/système (sans mot de
//                             passe), écriture = JSON des champs à modifier
//                             → sauvegarde + redémarrage
//    - STATE   (notify)     : état JSON de l'application (consignes, mesure,
//                             chauffe, IP…), notifié à chaque changement et
//                             en réponse à la commande "info"
//    - COMMAND (write)      : commande JSON, mêmes messages que MQTT
//                             (cf. MQTT.md) + mise à jour du firmware :
//                             {"command":"ota_begin","size":N,"md5":"…"}
//                             {"command":"ota_end"} / {"command":"ota_abort"}
//    - STATUS  (notify)     : {"ok":bool,"message":"..."} du dernier message
//                             CONFIG ou COMMAND traité
//    - OTA     (write)      : morceaux successifs de l'image firmware, entre
//                             ota_begin et ota_end (écriture avec réponse :
//                             l'appli attend chaque accusé, d'où le contrôle
//                             de flux)
//
//  Les callbacks tournent dans la tâche Bluetooth : ils ne font que mettre le
//  message en file, traité dans ble_loop() appelé depuis loop() (donc sans
//  concurrence avec la régulation ni avec la NVS). Seule exception : les
//  morceaux d'image OTA sont écrits en flash directement dans le callback,
//  l'accusé n'étant envoyé qu'une fois l'écriture faite.
// -------------------------------------------------------
enum BleMsgType : uint8_t { BLE_MSG_COMMAND, BLE_MSG_CONFIG, BLE_MSG_DISCONNECT };

struct BleMsg {

    BleMsgType type;
    char       json[BLE_MSG_MAX_LEN];
};

static bool                 ble_started     = false;
static volatile bool        suspended       = false;
static QueueHandle_t        queue           = nullptr;
static BLEServer*           server          = nullptr;
static BLECharacteristic*   state_char      = nullptr;
static BLECharacteristic*   status_char     = nullptr;
static bool                 restart_pending = false;
static uint32_t             restart_at_ms   = 0;
static app_command_callback on_command_cb   = nullptr;
static app_state_callback   get_state_cb    = nullptr;
static void*                cb_context      = nullptr;

// Mise à jour du firmware (ota_active/ota_failed/ota_received partagés avec
// la tâche Bluetooth)
static volatile bool        ota_active      = false;
static volatile bool        ota_failed      = false;
static volatile uint32_t    ota_received    = 0;
static uint32_t             ota_size        = 0;

// Appelé depuis la tâche Bluetooth
static void enqueue(BleMsgType type, const String& json) {

    BleMsg msg;
    msg.type = type;
    if (json.length() >= sizeof(msg.json)) {

        Serial.println("[BLE] Message trop long, ignoré");
        return;
    }
    strcpy(msg.json, json.c_str());
    if (xQueueSend(queue, &msg, 0) != pdTRUE) {

        Serial.println("[BLE] File pleine, message perdu");
    }
}

static void set_status(bool ok, const String& message) {

    JsonDocument doc;
    doc["ok"]      = ok;
    doc["message"] = message;
    String out;
    serializeJson(doc, out);
    status_char->setValue(out);
    status_char->notify();
}

static void schedule_restart(void) {

    restart_at_ms   = millis() + BLE_RESTART_DELAY_MS;
    restart_pending = true;
}

class ConfigCallbacks : public BLECharacteristicCallbacks {

    void onRead(BLECharacteristic* characteristic) override {

        JsonDocument doc;
        config_to_json(doc);
        String out;
        serializeJson(doc, out);
        characteristic->setValue(out);
    }

    void onWrite(BLECharacteristic* characteristic) override {

        enqueue(BLE_MSG_CONFIG, characteristic->getValue());
        // Ne pas garder la valeur écrite (elle peut contenir un mot de passe)
        characteristic->setValue("");
    }
};

class CommandCallbacks : public BLECharacteristicCallbacks {

    void onWrite(BLECharacteristic* characteristic) override {

        enqueue(BLE_MSG_COMMAND, characteristic->getValue());
    }
};

class OtaCallbacks : public BLECharacteristicCallbacks {

    void onWrite(BLECharacteristic* characteristic) override {

        size_t length = characteristic->getLength();
        if (ota_active && !ota_failed && length) {

            if (Update.write(characteristic->getData(), length) == length) {

                ota_received = ota_received + length;
            } else {

                ota_failed = true;
            }
        }
        characteristic->setValue("");
    }
};

class ServerCallbacks : public BLEServerCallbacks {

    void onConnect(BLEServer*) override {

        // Bluedroid coupe l'annonce à chaque connexion : on la relance pour
        // qu'un second téléphone puisse aussi se connecter.
        Serial.println("[BLE] Client connected");
        if (!suspended) {

            BLEDevice::startAdvertising();
        }
    }

    void onDisconnect(BLEServer*) override {

        Serial.println("[BLE] Client disconnected");
        enqueue(BLE_MSG_DISCONNECT, "");
        if (!suspended) {

            BLEDevice::startAdvertising();
        }
    }
};

// -------------------------------------------------------
//  Traitement (contexte loop())
// -------------------------------------------------------
static void ota_stop(const char* reason) {

    if (ota_active) {

        ota_active = false;
        Update.abort();
        Serial.printf("[BLE] OTA aborted (%s) after %u bytes\n", reason, ota_received);
    }
}

static void handle_ota(const String& command, JsonDocument& doc) {

    if (command == "ota_begin") {

        ota_stop("restart");
        ota_size = doc["size"].as<uint32_t>();
        String md5 = doc["md5"].as<String>();
        if (!ota_size || !Update.begin(ota_size)) {

            set_status(false, "Image refusée (" + String(Update.errorString()) + ")");
            return;
        }
        if (md5.length() == 32) {

            Update.setMD5(md5.c_str());
        }
        ota_received = 0;
        ota_failed   = false;
        ota_active   = true;
        Serial.printf("[BLE] OTA begin: %u bytes\n", ota_size);
        set_status(true, "Prêt à recevoir l'image");

    } else if (command == "ota_end") {

        if (!ota_active) {

            set_status(false, "Aucune mise à jour en cours");
        } else if (ota_failed || ota_received != ota_size) {

            String error = ota_failed ? String(Update.errorString())
                                      : String(ota_received) + "/" + String(ota_size) + " octets reçus";
            ota_stop("error");
            set_status(false, "❌ Échec : " + error);
        } else {

            ota_active = false;
            if (Update.end(true)) {

                Serial.printf("[BLE] OTA success: %u bytes\n", ota_received);
                set_status(true, "✅ Mise à jour réussie — redémarrage…");
                schedule_restart();
            } else {

                set_status(false, "❌ Échec : " + String(Update.errorString()));
            }
        }

    } else {  // ota_abort

        ota_stop("by client");
        set_status(true, "Mise à jour annulée");
    }
}

static void handle_config(const char* json) {

    String error;
    if (config_update_from_json(json, error)) {

        config_save();
        set_status(true, "✅ Enregistré — redémarrage dans 2 s…");
        Serial.println("[BLE] Config saved → restart");
        schedule_restart();
    } else {

        set_status(false, error);
        Serial.println("[BLE] Config rejected: " + error);
    }
}

static void handle_command(const char* json) {

    JsonDocument doc;
    DeserializationError error = deserializeJson(doc, json);
    if (error || !doc.containsKey("command")) {

        Serial.println("BLE unexpected message: " + String(json));
        set_status(false, "Message invalide");
        return;
    }
    String command = doc["command"].as<String>();
    if (command.startsWith("ota_")) {

        handle_ota(command, doc);
    } else if (on_command_cb) {

        String result;
        bool ok = on_command_cb(cb_context, doc, result);
        set_status(ok, result);
        ble_publish_state();
    }
}

// -------------------------------------------------------
//  API
// -------------------------------------------------------
void ble_setup(app_command_callback on_command, app_state_callback get_state, void* context) {

    if (ble_started) {

        return;
    }
    ble_started   = true;
    on_command_cb = on_command;
    get_state_cb  = get_state;
    cb_context    = context;
    queue         = xQueueCreate(BLE_QUEUE_LEN, sizeof(BleMsg));

    BLEDevice::init(g_config.hostname.c_str());
    BLEDevice::setMTU(512); // JSON en une seule trame (l'appli demande 512)

    server = BLEDevice::createServer();
    server->setCallbacks(new ServerCallbacks());

    // 5 caractéristiques + 2 descripteurs : plus que les 15 handles par défaut
    BLEService* service = server->createService(BLEUUID(BLE_SERVICE_UUID), 20);
    BLECharacteristic* config_char = service->createCharacteristic(
        BLE_CHAR_CONFIG_UUID,
        BLECharacteristic::PROPERTY_READ | BLECharacteristic::PROPERTY_WRITE);
    config_char->setCallbacks(new ConfigCallbacks());
    state_char = service->createCharacteristic(
        BLE_CHAR_STATE_UUID,
        BLECharacteristic::PROPERTY_NOTIFY);
    state_char->addDescriptor(new BLE2902()); // Bluedroid ne le crée pas seul
    BLECharacteristic* command_char = service->createCharacteristic(
        BLE_CHAR_COMMAND_UUID,
        BLECharacteristic::PROPERTY_WRITE);
    command_char->setCallbacks(new CommandCallbacks());
    status_char = service->createCharacteristic(
        BLE_CHAR_STATUS_UUID,
        BLECharacteristic::PROPERTY_NOTIFY);
    status_char->addDescriptor(new BLE2902());
    BLECharacteristic* ota_char = service->createCharacteristic(
        BLE_CHAR_OTA_UUID,
        BLECharacteristic::PROPERTY_WRITE);
    ota_char->setCallbacks(new OtaCallbacks());
    service->start();

    // UUID du service dans l'annonce (filtre de scan de l'appli),
    // nom dans la réponse de scan (pas de place pour les deux dans 31 octets)
    BLEAdvertising* advertising = BLEDevice::getAdvertising();
    advertising->addServiceUUID(BLE_SERVICE_UUID);
    advertising->setScanResponse(true);
    BLEDevice::startAdvertising();
    Serial.println("[BLE] Advertising as: " + g_config.hostname);
    // WROOM-32 sans PSRAM : Bluedroid + WiFi + MQTT + WebServer, à surveiller
    Serial.printf("[BLE] Free heap: %u bytes\n", ESP.getFreeHeap());
}

void ble_publish_state(void) {

    if (ble_started && get_state_cb && server->getConnectedCount()) {

        JsonDocument doc;
        get_state_cb(cb_context, doc);
        String out;
        serializeJson(doc, out);
        state_char->setValue(out);
        state_char->notify();
    }
}

void ble_suspend(void) {

    if (!ble_started) {

        return;
    }
    suspended = true;
    ota_stop("suspend");
    BLEDevice::stopAdvertising();
    for (auto& peer : server->getPeerDevices(false)) {

        server->disconnect(peer.first);
    }
    // Laisse à la pile le temps de fermer proprement les connexions
    for (int i = 0; i < 50 && server->getConnectedCount(); i++) {

        delay(10);
    }
    Serial.println("[BLE] Suspended");
}

void ble_resume(void) {

    if (ble_started && suspended) {

        suspended = false;
        BLEDevice::startAdvertising();
        Serial.println("[BLE] Advertising resumed");
    }
}

void ble_loop(void) {

    BleMsg msg;
    while (queue && xQueueReceive(queue, &msg, 0) == pdTRUE) {

        switch (msg.type) {

            case BLE_MSG_COMMAND:
                handle_command(msg.json);
                break;
            case BLE_MSG_CONFIG:
                handle_config(msg.json);
                break;
            case BLE_MSG_DISCONNECT:
                ota_stop("disconnected");
                break;
        }
    }
    if (restart_pending && (int32_t)(millis() - restart_at_ms) >= 0) {

        ESP.restart();
    }
}
