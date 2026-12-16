#ifndef __BUTTON__
#define __BUTTON__

#include "globals.h"

/* buttons side
      USB(rear)
INC        ECO
PWR        LOK
DEC        SET
*/
/* /!\ PIN 34, 35, 36, 39 have no pulls */
#define BED1 0
#if BED1
#define BUTTON_PWR    35
#define BUTTON_DEC    32
#define BUTTON_SET    13
#define BUTTON_LOK    14
#else
#define BUTTON_PWR    32
#define BUTTON_DEC    13
#define BUTTON_SET    14
#define BUTTON_LOK    35
#endif
#define BUTTON_INC    27
#define BUTTON_ECO    33

typedef enum _io_change {

    IO_CHANGING,
    IO_STABLE,
    IO_CHANGED,
} io_change;

class Button {

public:
    Button(byte io_pin);
    virtual ~Button(void) {};

private:
    byte io_pin;
    io_change change;
    bool state;
    bool invert;
    uint debounce_ms;
    String name;

public:
    byte get_io_pin(void) { return(this->io_pin); }
    void set_change(io_change change) { this->change = change; };
    void set_debounce(uint debounce_ms) { this->debounce_ms = debounce_ms; };
    bool get_state(void);
    bool changed(void) { return(this->change == IO_CHANGED); }   // a changé d'état ce cycle
    bool refresh_state(uint loop_time_ms);
};

Button* button(byte io_pin);
bool button_refresh_state(uint loop_time_ms);
void button_create(void);
#endif // __BUTTON__
