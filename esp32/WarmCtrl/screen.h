#ifndef __SCREEN__
#define __SCREEN__

#include <Adafruit_GFX.h>    // Core graphics library
#include <Adafruit_ST7735.h> // Hardware-specific library for ST7735
#include <Adafruit_ST7789.h> // Hardware-specific library for ST7789
#include <SPI.h>
#include "globals.h"

class Screen {

public:
    Screen(void);
    virtual ~Screen(void) {};
private:
    bool line_ongoing;
    bool eco_on;
    bool heat_on;
    uint16_t screen_width;
    uint16_t screen_height;
    uint16_t tube_height;
    int screen_off_ms;
    uint power_count;
    // 0: default ON, 1:TOP, 2:RIGHT, 3:BTTOM, 4:LEFT, 5:OFF, 6:INFO 
    uint power_side;
    double max_temp_deg;
    Adafruit_ST7735* screen;

public:
    bool init(void);
    void backlight(bool light_on);
    void display_info(void);
    void display_saved(void);
    void display_temp_read(double temp);
    void display_temp_ref(double temp);
    void display_eco(bool on) { this->eco_on = on; }
    void display_heat(bool on) { this->heat_on = on; }
    void clear(void) { this->screen->fillScreen(ST77XX_BLACK); }
    bool refresh_power_state(bool start, uint line_speed);
    void update_backlight(uint loop_time_ms);
};

Screen* screen_create(void);
#endif // __SCREEN__
