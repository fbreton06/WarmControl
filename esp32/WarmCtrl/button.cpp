#include "button.h"

#define DEFAULT_DEBOUNCE_TIME_MS 100


static byte io_pins[] = { BUTTON_INC, BUTTON_PWR, BUTTON_DEC, BUTTON_ECO, BUTTON_SET, BUTTON_LOK };
static byte io_pulls[] = { INPUT_PULLUP, INPUT_PULLUP, INPUT_PULLUP, INPUT_PULLUP, INPUT_PULLUP, INPUT };
static const char* io_names[] = { "Inc", "Power", "Dec", "Eco", "Settings", "Lock" };
static Button* buttons[ARRAY_SIZE(io_pins)];

int get_index(byte io_pin) {

    int index = 0;
    while (io_pins[index] != io_pin) index++;
    return(index);
}

static void IRAM_ATTR interrupt_btn_cb(void* arg) {

    Button* pbutton = (Button *)arg;
    detachInterrupt(digitalPinToInterrupt(pbutton->get_io_pin()));
    pbutton->set_change(IO_CHANGING);
    pbutton->set_debounce(DEFAULT_DEBOUNCE_TIME_MS);
}

Button::Button(byte io_pin) {

    static_assert(ARRAY_SIZE(io_pins) == ARRAY_SIZE(io_pulls), "Incoherence between io_pins and io_pulls array");
    this->io_pin = io_pin;
    this->name = io_names[get_index(io_pin)];
    this->change = IO_STABLE;
    this->state = false;
    this->invert = true;
    this->debounce_ms = 0;
    pinMode(this->io_pin, io_pulls[get_index(io_pin)]);
    this->state = digitalRead(this->io_pin);
    attachInterruptArg(digitalPinToInterrupt(this->io_pin), interrupt_btn_cb, this, RISING|FALLING);
}

bool Button::get_state(void) {

  return this->invert ? !this->state : this->state;
}

bool Button::refresh_state(uint loop_time_ms) {

    if (this->change == IO_CHANGING) {

        if (this->debounce_ms >= loop_time_ms) {

            // Décompte de la fenêtre d'anti-rebond (initialisée à
            // DEFAULT_DEBOUNCE_TIME_MS par l'ISR) jusqu'à épuisement.
            this->debounce_ms -= loop_time_ms;
        } else {

            this->change = (digitalRead(this->io_pin) != this->state) ? IO_CHANGED : IO_STABLE;
            this->state = digitalRead(this->io_pin);
            this->debounce_ms = 0;
            attachInterruptArg(digitalPinToInterrupt(this->io_pin), interrupt_btn_cb, this, RISING|FALLING);
            #if DEBUG_TRACE
            if (this->change == IO_CHANGED) {

              Serial.print("Button ");
              Serial.print(this->name);
              Serial.print(" state change to: ");
              Serial.println(this->get_state());
            }
            #endif
        }
    } else {

        this->change = IO_STABLE;
    }
    return this->change == IO_CHANGED;
}

Button* button(byte io_pin) {

    return(buttons[get_index(io_pin)]);
}

bool button_refresh_state(uint loop_time_ms) {

    bool any_changed = false;
    for (int index = 0 ; index < ARRAY_SIZE(io_pins) ; index++) {

        if (buttons[index]->refresh_state(loop_time_ms)) {

            any_changed = true;
        }
    }
    return any_changed;
}

void button_create(void) {

    for (uint index = 0 ; index < ARRAY_SIZE(io_pins) ; index++) {

        buttons[index] = new Button(io_pins[index]);
    }
}
