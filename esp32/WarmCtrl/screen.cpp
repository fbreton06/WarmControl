#include "screen.h"
#include "temp.h"

/*
#define ST77XX_BLACK 0x0000
#define ST77XX_WHITE 0xFFFF
#define ST77XX_RED 0xF800
#define ST77XX_GREEN 0x07E0
#define ST77XX_BLUE 0x001F
#define ST77XX_CYAN 0x07FF
#define ST77XX_MAGENTA 0xF81F
#define ST77XX_YELLOW 0xFFE0
#define ST77XX_ORANGE 0xFC00
x,y = point
r = radius
w = width
h = height
c = color
s = size
    screen.fillScreen(c)
    screen.setCursor(x, y)
    screen.setTextColor(c)
    screen.setTextColor(c,bg_c)
    screen.setTextSize(s)  => "88" with s=3:36x24 s=:48x32
    screen.setTextWrap(true) (too long -> wrap auto to next line)
    screen.print("test")
    screen.drawRect(x,y,w,h,c)
    screen.fillRect(x,y,w,h,c)
    screen.drawFastVLine(x,y,h,c)
    screen.drawFastHLine(x,y,w,c)
    screen.drawLine(x1,y1,x2,y2,c)
#define TUBE 8
    screen.drawCircle(x,y,r,c)
    screen.fillCircle(x,y,r,c)
    screen.drawTriangle(x,y,r,c)
    screen.fillTriangle(x,y,r,c)
    screen.drawRoundRect(x,y,w,h,r,c)
    screen.fillRoundRect(x,y,w,h,r,c)
    screen.width() => 160
    screen.height() => 128
    screen.setRotation(d) // 0:0, 1:90, 2:180, 3:270
    screen.getCursorX() => int16
    screen.getCursorY() => int16
*/

#define MARGE 12

/*
 Disposition (paysage 160x128) :
   - à gauche : thermomètre (mercure = mesure, échelle TUBE_MIN..TUBE_MAX °C,
     graduations tous les 5 °C, repère triangulaire = consigne active)
   - à droite : MESURE en grand, CONSIGNE (orange, verte en mode éco), puis
     une ligne d'état : badge ECO et flamme CHAUFFE (allumés ou grisés)
 Les textes sont dessinés avec leur fond (setTextColor(fg, bg)) et seules
 les zones qui changent sont redessinées : pas d'effacement visible.
*/
#define TUBE_X         20     // axe du thermomètre
#define TUBE_WIDTH     12
#define TUBE_ROUND      6
#define TUBE_TOP        6
#define BULB_Y        110
#define BULB_RAYON     13
#define TUBE_MIN      5.0     // °C en bas du tube
#define TUBE_MAX     30.0     // °C en haut du tube
#define PANEL_X        44     // début de la zone de texte

#define COLOR_GRAY      0x8410
#define COLOR_DARKGRAY  0x39E7
#define COLOR_ORANGE    0xFD20

#define IO_PIN_RESET  16
#define IO_PIN_CS0     5
#define IO_PIN_RS_DC  26
#define IO_PIN_LIGHT   4

#define SCREEN_ROTATE  1

#define SCREEN_OFF_MS 30000

static Screen* screen;

// Bas et haut de la colonne de mercure (intérieur du tube)
static const int16_t level_top    = TUBE_TOP + TUBE_ROUND;
static const int16_t level_bottom = BULB_Y - BULB_RAYON + 2;

Screen::Screen(void) {

    pinMode(IO_PIN_LIGHT, OUTPUT);
    this->screen = new Adafruit_ST7735(IO_PIN_CS0, IO_PIN_RS_DC, IO_PIN_RESET);
    this->backlight(false);
    this->screen->initR(INITR_BLACKTAB);
    this->screen->setRotation(SCREEN_ROTATE);
    this->screen->setTextWrap(false);
    this->screen_width = this->screen->width();
    this->screen_height = this->screen->height();
    this->screen_off_ms = 0;
    this->power_side = 0;
    this->heat_on = false;
    this->eco_on = false;
    this->last_ref = NAN;
    this->init();
}

void Screen::invalidate(void) {

    this->drawn_read    = NAN;
    this->drawn_ref     = NAN;
    this->drawn_ref_eco = -1;
    this->drawn_eco     = -1;
    this->drawn_heat    = -1;
    this->drawn_level   = -1;
}

bool Screen::init(void) {

    if (this->power_side < 6) {

        this->clear();
        this->invalidate();
        // Thermomètre : tube, réservoir et graduations tous les 5 °C
        this->screen->drawRoundRect(TUBE_X - TUBE_WIDTH / 2, TUBE_TOP, TUBE_WIDTH, BULB_Y - TUBE_TOP, TUBE_ROUND, ST77XX_WHITE);
        this->screen->fillCircle(TUBE_X, BULB_Y, BULB_RAYON, ST77XX_WHITE);
        this->screen->fillCircle(TUBE_X, BULB_Y, BULB_RAYON - 1, ST77XX_RED);
        for (int deg = 10; deg < TUBE_MAX; deg += 5) {

            int16_t y = this->tube_level(deg);
            this->screen->drawFastHLine(TUBE_X - TUBE_WIDTH / 2 - (deg == 20 ? 6 : 4), y, deg == 20 ? 5 : 3, COLOR_GRAY);
        }
        // Libellés
        this->screen->setTextSize(1);
        this->screen->setTextColor(COLOR_GRAY, ST77XX_BLACK);
        this->screen->setCursor(PANEL_X, 6);
        this->screen->print("MESURE");
        this->screen->setCursor(PANEL_X, 58);
        this->screen->print("CONSIGNE");
        this->screen->drawFastHLine(PANEL_X, 50, this->screen_width - PANEL_X - 6, COLOR_DARKGRAY);
        this->backlight(true);
        this->power_side = 0;
        this->screen_off_ms = 0;
    }
    return (this->power_side < 6);
}

void Screen::backlight(bool light_on) {

    if (light_on) {

        this->screen_off_ms = 0;
        digitalWrite(IO_PIN_LIGHT, HIGH);
    } else {

        digitalWrite(IO_PIN_LIGHT, LOW);
    }
}

// Ordonnée du niveau correspondant à temp dans le tube (bornée à l'échelle)
int16_t Screen::tube_level(double temp) {

    double ratio = (temp - TUBE_MIN) / (TUBE_MAX - TUBE_MIN);
    ratio = (ratio < 0) ? 0 : ((ratio > 1) ? 1 : ratio);
    return level_bottom - int16_t(ratio * (level_bottom - level_top));
}

// Symbole « °C » après une valeur : petit cercle + C, à la taille du texte
void Screen::draw_unit(int16_t x, int16_t y, uint8_t size, uint16_t color) {

    uint8_t unit_size = (size > 2) ? 2 : size;
    this->screen->drawCircle(x + size + 1, y + size + 1, size, color);
    this->screen->setTextSize(unit_size);
    this->screen->setTextColor(color, ST77XX_BLACK);
    this->screen->setCursor(x + 2 * size + 5, y);
    this->screen->print("C");
}

void Screen::print_centered(const String& text, uint8_t size, uint16_t color, int16_t y) {

    int16_t  x1, y1;
    uint16_t width, height;
    this->screen->setTextSize(size);
    this->screen->getTextBounds(text, 0, 0, &x1, &y1, &width, &height);
    if (width > this->screen_width - 8 && size > 1) {

        // Trop long (hostname…) : taille inférieure
        this->print_centered(text, size - 1, color, y);
        return;
    }
    this->screen->setTextColor(color);
    this->screen->setCursor((this->screen_width - width) / 2, y);
    this->screen->print(text);
}

void Screen::display_info(void) {

    if (this->power_side < 6) {

        this->clear();
        this->screen->drawRoundRect(0, 0, this->screen_width, this->screen_height, 8, COLOR_DARKGRAY);
        String ip = wifi_get_ip_address();
        this->print_centered("WarmCtrl", 2, COLOR_ORANGE, 12);
        this->print_centered(VERSION, 2, ST77XX_WHITE, 40);
        this->print_centered(g_config.hostname, 2, ST77XX_CYAN, 68);
        if (wifi_get_link() == WIFI_LINK_OFF) {

            this->print_centered("WiFi coupe", 1, COLOR_GRAY, 98);
            this->print_centered("config. par Bluetooth", 1, COLOR_GRAY, 110);
        } else if (ip.isEmpty()) {

            this->print_centered("WiFi: connexion...", 1, COLOR_GRAY, 98);
            this->print_centered(g_config.wifi_ssid, 1, COLOR_GRAY, 110);
        } else {

            this->print_centered("http://" + ip, 1, ST77XX_WHITE, 104);
        }
        this->backlight(true);
        this->screen_off_ms = -1;
        this->power_side = 6;
    } else {

        this->screen_off_ms = 0;
        this->power_side = 0;
        this->init();
    }
}

void Screen::display_saved(void) {

    // Bannière de confirmation transitoire, uniquement en vue normale (power_side == 0).
    // L'appelant restaure ensuite l'affichage (init + display_temp_*).
    if (!this->power_side) {

        int16_t  x, y;
        uint16_t width, height;
        const char* msg = "SAUVE";
        this->screen->setTextSize(2);
        this->screen->getTextBounds(msg, 0, 0, &x, &y, &width, &height);
        int16_t bx = (this->screen_width  - width)  / 2 - 10;
        int16_t by = (this->screen_height - height) / 2 - 8;
        this->screen->fillRoundRect(bx, by, width + 20, height + 16, 8, ST77XX_GREEN);
        this->screen->setTextColor(ST77XX_BLACK);
        this->screen->setCursor((this->screen_width - width) / 2, (this->screen_height - height) / 2);
        this->screen->print(msg);
        this->backlight(true);
    }
}

void Screen::draw_order(void) {

    // Consigne active : valeur (orange, verte en éco) et repère sur le tube
    uint16_t color = this->eco_on ? ST77XX_GREEN : COLOR_ORANGE;
    char text[8];
    snprintf(text, sizeof(text), "%5.2f", this->last_ref);
    this->screen->setTextSize(2);
    this->screen->setTextColor(color, ST77XX_BLACK);
    this->screen->setCursor(PANEL_X, 70);
    this->screen->print(text);
    this->draw_unit(PANEL_X + 62, 70, 2, color);

    int16_t x = TUBE_X + TUBE_WIDTH / 2 + 2;
    this->screen->fillRect(x, level_top - 4, 7, level_bottom - level_top + 9, ST77XX_BLACK);
    int16_t y = this->tube_level(this->last_ref);
    this->screen->fillTriangle(x, y, x + 6, y - 4, x + 6, y + 4, color);

    this->drawn_ref     = this->last_ref;
    this->drawn_ref_eco = this->eco_on;
}

void Screen::draw_status(void) {

    // Badge ECO
    uint16_t eco_color = this->eco_on ? ST77XX_GREEN : COLOR_DARKGRAY;
    this->screen->fillRoundRect(PANEL_X, 100, 42, 22, 5, this->eco_on ? ST77XX_GREEN : ST77XX_BLACK);
    this->screen->drawRoundRect(PANEL_X, 100, 42, 22, 5, eco_color);
    this->screen->setTextSize(2);
    this->screen->setTextColor(this->eco_on ? ST77XX_BLACK : COLOR_DARKGRAY);
    this->screen->setCursor(PANEL_X + 4, 104);
    this->screen->print("ECO");

    // Flamme CHAUFFE
    uint16_t heat_color = this->heat_on ? COLOR_ORANGE : COLOR_DARKGRAY;
    int16_t fx = PANEL_X + 56;
    this->screen->fillRect(fx - 6, 98, 13, 26, ST77XX_BLACK);
    this->screen->fillTriangle(fx - 5, 114, fx + 5, 114, fx, 99, heat_color);
    this->screen->fillCircle(fx, 116, 5, heat_color);
    if (this->heat_on) {

        this->screen->fillCircle(fx, 117, 2, ST77XX_YELLOW);   // cœur de la flamme
    }
    this->screen->setTextSize(1);
    this->screen->setTextColor(heat_color, ST77XX_BLACK);
    this->screen->setCursor(fx + 9, 108);
    this->screen->print("CHAUFFE");

    this->drawn_eco  = this->eco_on;
    this->drawn_heat = this->heat_on;
}

void Screen::display_temp_read(double temp) {

    if (!this->power_side) {

        bool error = (temp == ERROR_TEMP);

        // Mercure : seule la différence de hauteur est redessinée
        int16_t level = error ? level_bottom : this->tube_level(temp);
        if (level != this->drawn_level) {

            int16_t x = TUBE_X - TUBE_WIDTH / 2 + 2;
            this->screen->fillRect(x, level_top, TUBE_WIDTH - 4, level - level_top, ST77XX_BLACK);
            this->screen->fillRect(x, level, TUBE_WIDTH - 4, level_bottom - level + 1, ST77XX_RED);
            this->drawn_level = level;
        }

        // Mesure : 4 caractères cadrés à droite, fond noir (pas d'effacement)
        if (!(temp == this->drawn_read)) {

            char text[8];
            if (error) {
                snprintf(text, sizeof(text), "Err ");
            } else {
                snprintf(text, sizeof(text), "%4.1f", temp);
            }
            this->screen->setTextSize(3);
            this->screen->setTextColor(error ? ST77XX_RED : ST77XX_WHITE, ST77XX_BLACK);
            this->screen->setCursor(PANEL_X, 18);
            this->screen->print(text);
            this->screen->fillRect(PANEL_X + 74, 16, this->screen_width - PANEL_X - 74, 28, ST77XX_BLACK);
            if (!error) {
                this->draw_unit(PANEL_X + 74, 18, 3, ST77XX_WHITE);
            }
            this->drawn_read = temp;
        }

        // Couleur de la consigne liée au mode éco
        if (!isnan(this->last_ref) && (this->drawn_ref_eco != this->eco_on)) {

            this->draw_order();
        }
        if ((this->drawn_eco != this->eco_on) || (this->drawn_heat != this->heat_on)) {

            this->draw_status();
        }
    }
}

void Screen::display_temp_ref(double temp) {

    this->last_ref = temp;
    if (!this->power_side && (!(temp == this->drawn_ref) || (this->drawn_ref_eco != this->eco_on))) {

        this->draw_order();
    }
}

bool Screen::refresh_power_state(bool start, uint line_speed) {

    uint16_t width, height;
    int16_t  x, y;

    if (start) {

        this->power_side = 1;
        this->power_count = 0;
        this->clear();
        this->screen->setTextColor(ST77XX_RED);
        this->screen->setTextSize(3);
        this->screen->getTextBounds("OFF", this->screen->getCursorX(), this->screen->getCursorY(), &x, &y, &width, &height);
        this->screen->setCursor((this->screen_width - width) / 2, (this->screen_height - height) / 2);
        this->screen->println("OFF");
    }
    if (this->power_side > 0 && this->power_side < 5) {

        if (this->power_count <= line_speed) {

            this->power_count++;
            switch (this->power_side) {

                case 1: // Top line
                    width = int((this->power_count * (this->screen_width - 2*MARGE)) / line_speed);
                    height = 6;
                    x = MARGE;
                    y = MARGE;
                    break;

                case 2: // Right line
                    width = 6;
                    height = int((this->power_count * (this->screen_height - 2*MARGE)) / line_speed);
                    x = this->screen_width - MARGE;
                    y = MARGE;
                    break;

                case 3: // Bottom line
                    width = int((this->power_count * (this->screen_width - 2*MARGE)) / line_speed);
                    height = 6;
                    x = this->screen_width - MARGE - width + height;
                    y = this->screen_height - MARGE;
                    break;

                case 4:  // Left line
                    width = 6;
                    height = int((this->power_count * (this->screen_height - 2*MARGE)) / line_speed);
                    x = MARGE;
                    y = this->screen_height - MARGE - height + width;
                    break;

                default: // Unused
                    break;
            }
            this->screen->fillRoundRect(x, y, width, height, 6, ST77XX_RED);
        } else {

            this->power_side++;
            this->power_count = 0;
        }
    }
    return this->power_side == 5;
}

void Screen::update_backlight(uint loop_time_ms) {

    if (this->screen_off_ms >= 0) {

        this->screen_off_ms += loop_time_ms;
        if (this->screen_off_ms >= SCREEN_OFF_MS) {

            this->backlight(false);
        }
    }
}

Screen* screen_create(void) {

    screen = new Screen();
    return screen;
}
