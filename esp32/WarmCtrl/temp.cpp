#include "temp.h"
#include "globals.h"

#define TEMP_PRECISION    10
#define IO_PIN_ONE_WIRE   17

static Temp* temp;

Temp::Temp(void) {

    this->one_wire = new OneWire(IO_PIN_ONE_WIRE);
    #if DEBUG_EMUL
    this->sensors  = NULL;
    this->detected = true;
    #else
    this->sensors  = new DallasTemperature(this->one_wire);
    this->detected = false;
    #endif

    // Utilise les valeurs NVS chargées dans g_config
    this->ref_deg  = g_config.temp_ref;
    this->eco_deg  = g_config.temp_eco;
    this->eco_mode = g_config.eco_mode;   // mode éco restauré depuis la NVS
}

bool Temp::scanner(void) {

    if (!this->detected) {

        if (!this->one_wire->search(this->address)) {

            this->one_wire->reset_search();
        } else {

            Serial.print("ROM = ");
            for (byte i = 0; i < 8; i++) {
                Serial.print(" 0x");
                Serial.print(this->address[i], HEX);
                if (i != 7) Serial.print(", ");
            }
            Serial.println();

            if (OneWire::crc8(this->address, 7) != this->address[7]) {
                Serial.println("CRC is not valid!");
            } else {
                switch (this->address[0]) {
                    case 0x10: Serial.println("  Chip = DS18S20"); break;
                    case 0x28: Serial.println("  Chip = DS18B20"); break;
                    case 0x22: Serial.println("  Chip = DS1822");  break;
                    default:
                        Serial.println("Device is not a DS18x20 family device.");
                        return false;
                }
                Serial.print("Locating devices... Found ");
                Serial.print(this->sensors->getDeviceCount(), DEC);
                Serial.println(" devices.");
                Serial.println(this->sensors->isParasitePowerMode()
                    ? "Parasite power: ON" : "Parasite power: OFF");

                if (!this->sensors->getAddress(this->address, 0)) {
                    Serial.println("Unable to find address for Device 0");
                }
                this->sensors->setResolution(this->address, TEMP_PRECISION);
                Serial.print("Device 0 Resolution: ");
                Serial.println(this->sensors->getResolution(this->address), DEC);
                this->detected = true;
            }
        }
    }
    return this->detected;
}

void Temp::set_value(double value) {

    if (this->eco_mode) {
        this->eco_deg = check_high_bound(check_low_bound(value), this->ref_deg);
    } else {
        this->ref_deg = check_low_bound(check_high_bound(value), this->eco_deg);
    }
}

double Temp::read(void) {

    double temp_deg = ERROR_TEMP;
    if (this->scanner()) {
        if (this->sensors) {
            this->sensors->requestTemperatures();
            temp_deg = this->sensors->getTempC(this->address);
            // Capteur absent/non prêt : DallasTemperature renvoie -127
            // (DEVICE_DISCONNECTED_C) ou 85.0 (valeur de power-on). On remonte
            // ces deux cas comme ERROR_TEMP pour déclencher la gestion d'erreur.
            if (temp_deg == DEVICE_DISCONNECTED_C || temp_deg == 85.0) {
                temp_deg = ERROR_TEMP;
            }
        } else {
            temp_deg = 18.8; // émulation
        }
    }
    return temp_deg;
}

Temp* temp_create(void) {
    temp = new Temp();
    return temp;
}
