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
#define RAYON 16
#define INTER 6
#define TUBE_WIDTH 12
#define TUBE_ROUND  6

#define IO_PIN_RESET  16
#define IO_PIN_CS0     5
#define IO_PIN_RS_DC  26
#define IO_PIN_LIGHT   4

#define SCREEN_ROTATE  1

#define SCREEN_OFF_MS 30000

static Screen* screen;

Screen::Screen(void) {

    pinMode(IO_PIN_LIGHT, OUTPUT);
    this->screen = new Adafruit_ST7735(IO_PIN_CS0, IO_PIN_RS_DC, IO_PIN_RESET);
    this->backlight(false);
    this->screen->initR(INITR_BLACKTAB);
    this->screen->setRotation(SCREEN_ROTATE);
    this->screen->setTextWrap(false);
    this->screen_width = this->screen->width();
    this->screen_height = this->screen->height();
    this->tube_height = screen_height - 2 * (RAYON + MARGE) + TUBE_ROUND;
    this->screen_off_ms = 0;
    this->power_side = 0;
    this->heat_on = false;
    this->eco_on = false;
    this->init();
}

bool Screen::init(void) {

    if (this->power_side < 6) {

        this->clear();
        this->screen->drawRoundRect(this->screen_width / 2 - TUBE_WIDTH / 2, MARGE, TUBE_WIDTH, this->tube_height, TUBE_ROUND, ST77XX_WHITE);
        this->screen->drawCircle(this->screen_width / 2, this->screen_height - MARGE - RAYON, RAYON, ST77XX_WHITE);
        this->screen->fillCircle(this->screen_width / 2, this->screen_height - MARGE - RAYON, RAYON - 1, ST77XX_RED);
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

void Screen::display_info(void) {

    if (this->power_side < 6) {

        this->clear();
        this->screen->drawRect(0, 0, this->screen_width, this->screen_height, ST77XX_WHITE);
        int16_t  x, y;
        uint16_t width[3], height[3], total_height = 0;
        uint16_t colors[3] = { ST77XX_RED, ST77XX_GREEN, ST77XX_BLUE };
        uint8_t size[3] = { 3, 2, 1 };
        String infos[3] = { VERSION, g_config.hostname, String("http://") + wifi_get_ip_address() };
        for (int i =0 ; i < 3 ; i++) {

            this->screen->setTextSize(size[i]);
            this->screen->getTextBounds(infos[i], this->screen->getCursorX(), this->screen->getCursorY(), &x, &y, &width[i], &height[i]);
            total_height += height[i];
        }
        y = (this->screen_height - (total_height + 2*INTER)) / 2;
        for (int i =0 ; i < 3 ; i++) {

            x = (this->screen_width - width[i]) / 2;
            this->screen->setTextSize(size[i]);
            this->screen->setTextColor(colors[i]);
            this->screen->setCursor(x, y);
            this->screen->println(infos[i]);
            y += height[i] + INTER;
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
        this->screen->setTextColor(ST77XX_GREEN);
        this->screen->getTextBounds(msg, 0, 0, &x, &y, &width, &height);
        int16_t bx = (this->screen_width  - width)  / 2 - 8;
        int16_t by = (this->screen_height - height) / 2 - 6;
        this->screen->fillRoundRect(bx, by, width + 16, height + 12, 6, ST77XX_BLACK);
        this->screen->drawRoundRect(bx, by, width + 16, height + 12, 6, ST77XX_GREEN);
        this->screen->setCursor((this->screen_width - width) / 2, (this->screen_height - height) / 2);
        this->screen->println(msg);
        this->backlight(true);
    }
}

void Screen::display_temp_read(double temp) {

    if (!this->power_side) {

        int16_t  x, y;
        uint16_t width, height;
        // TUBE of mercure
        // Clear widget
        uint16_t size = 0;
        uint16_t max = this->tube_height - 2 * TUBE_ROUND;
        this->screen->fillRect(this->screen_width / 2 - (TUBE_WIDTH - 1) / 2, MARGE + TUBE_ROUND, TUBE_WIDTH - 2, max - size, ST77XX_BLACK);
        if (temp >= MIN_TEMP_DEG && temp <= MAX_TEMP_DEG) {

            // Set red widget size
            size = (temp * max) / MAX_TEMP_DEG;
            this->screen->fillRect(this->screen_width / 2 - (TUBE_WIDTH - 1) / 2, MARGE + TUBE_ROUND + max - size, TUBE_WIDTH - 2, size + TUBE_ROUND, ST77XX_RED);
        }
        // TEMP measured
        // Set text properties
        this->screen->setTextColor(ST77XX_RED);
        this->screen->setTextSize(3);
        // Compute text size
        this->screen->getTextBounds("88.8", this->screen->getCursorX(), this->screen->getCursorY(), &x, &y, &width, &height);
        // Clear previous text
        this->screen->setCursor((MARGE + this->screen_width + TUBE_WIDTH) / 2, MARGE + (this->tube_height - height) / 2);
        this->screen->fillRect((MARGE + this->screen_width + TUBE_WIDTH) / 2, MARGE + (this->tube_height - height) / 2, width, height, ST77XX_BLACK);
        // Print new text — "Err" si capteur HS, sinon la température mesurée
        if (temp == ERROR_TEMP) {
            this->screen->println("Err");
        } else {
            this->screen->println(temp, 1);
        }
        // HEAT state
        const int rayon = 8;
        this->screen->fillCircle(this->screen_width - 1*MARGE - rayon, this->screen_height - 3*MARGE + rayon, rayon, this->heat_on ? ST77XX_RED : ST77XX_BLUE);
        // ECO state
        // Set text properties
        this->screen->setTextColor(ST77XX_GREEN);
        this->screen->setTextSize(2);
        // Compute text size
        this->screen->getTextBounds("ECO", this->screen->getCursorX(), this->screen->getCursorY(), &x, &y, &width, &height);
        // Clear previous text
        this->screen->setCursor(MARGE, this->screen_height - 3*MARGE);
        this->screen->fillRect(MARGE, this->screen_height - 3*MARGE, width, height, ST77XX_BLACK);
        if (this->eco_on) {
            // Print new text
            this->screen->println("ECO");
        }
    }
}

void Screen::display_temp_ref(double temp) {

    if (!this->power_side) {

        int16_t  x, y;
        uint16_t width, height;
        // Set text properties
        this->screen->setTextColor(ST77XX_WHITE);
        this->screen->setTextSize(2);
        // Compute text size
        this->screen->getTextBounds("88.88", this->screen->getCursorX(), this->screen->getCursorY(), &x, &y, &width, &height);
        // Clear previous text
        this->screen->setCursor(MARGE, MARGE + (this->tube_height - height) / 2);
        this->screen->fillRect(MARGE, MARGE + (this->tube_height - height) / 2, width, height, ST77XX_BLACK);
        // Print new text
        this->screen->println(temp, 2);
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
