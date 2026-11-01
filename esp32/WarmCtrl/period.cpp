#include "period.h"

Period::Period(uint period_ms, uint loop_time_ms) { 

    this->period = uint(period_ms / loop_time_ms);
    this->count = 0;
}

bool Period::loop(void) {

    if (this->count < this->period) {

        this->count++;
        return false;
    } else {

        this->count = 0;
        return true;
    }
}
