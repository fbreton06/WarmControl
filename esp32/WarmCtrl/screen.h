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
    int screen_off_ms;
    uint power_count;
    // 0: default ON, 1:TOP, 2:RIGHT, 3:BTTOM, 4:LEFT, 5:OFF, 6:INFO
    uint power_side;
    Adafruit_ST7735* screen;
    // Dernier état dessiné : seul ce qui change est redessiné (pas de scintillement)
    double drawn_read;     // NAN = à redessiner
    double drawn_ref;      // NAN = à redessiner
    double last_ref;       // dernière consigne reçue
    int8_t drawn_ref_eco;  // couleur de la consigne dessinée (-1 = à redessiner)
    int8_t drawn_eco;      // -1 = à redessiner
    int8_t drawn_heat;     // -1 = à redessiner
    int16_t drawn_level;   // hauteur du mercure dessinée (-1 = à redessiner)

private:
    void invalidate(void);
    int16_t tube_level(double temp);
    void draw_order(void);
    void draw_status(void);
    void draw_unit(int16_t x, int16_t y, uint8_t size, uint16_t color);
    void print_centered(const String& text, uint8_t size, uint16_t color, int16_t y);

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
