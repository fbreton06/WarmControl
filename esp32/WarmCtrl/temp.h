#ifndef __TEMP__
#define __TEMP__

#include <OneWire.h>
#include <DallasTemperature.h>
#include "globals.h"

#define MAX_TEMP_ERROR_MS 3600000 // After 1hour without valid measure we need to stop regulation: sensor is probably dead
#define ERROR_TEMP           88.8
#define MIN_TEMP_DEG          5.0
#define MAX_TEMP_DEG         45.0
#define STEP_TEMP_DEG 0.25

class Temp {

public:
    Temp(void);
    virtual ~Temp(void) {};

private:
    OneWire* one_wire;
    DallasTemperature* sensors;
    DeviceAddress address;
    bool detected;
    bool eco_mode;
    double ref_deg;
    double eco_deg;

private:
    bool scanner(void);

public:
    void set_eco_mode(bool eco_mode) { this->eco_mode = eco_mode; }
    bool get_eco_mode(void) { return(this->eco_mode); }
    double get_ref_deg(void) { return(this->ref_deg); }
    double get_eco_deg(void) { return(this->eco_deg); }
    double check_low_bound(double temp, double low_bound=MIN_TEMP_DEG) { return (temp > low_bound) ? temp: low_bound; }
    double check_high_bound(double temp, double high_bound=MAX_TEMP_DEG) { return (temp < high_bound) ? temp: high_bound; }
    void inc(void) { set_value(get_value() + STEP_TEMP_DEG); }
    void dec(void) { set_value(get_value() - STEP_TEMP_DEG); }
    double get_value(void) { return (this->eco_mode ? this->eco_deg : this->ref_deg); }
    void   set_value(double value);
    // Fixe les deux consignes ; la consigne éco reste inférieure ou égale à la normale
    void   set_orders(double ref_deg, double eco_deg) {
        this->ref_deg = check_high_bound(check_low_bound(ref_deg));
        this->eco_deg = check_high_bound(check_low_bound(eco_deg), this->ref_deg);
    }
    double read(void);
};

Temp* temp_create(void);
#endif // __TEMP__
