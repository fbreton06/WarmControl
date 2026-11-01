#ifndef __PERIOD__
#define __PERIOD__

#include "globals.h"

class Period {

public:
    Period(uint period_ms, uint loop_time_ms);
    virtual ~Period(void) {};

private:
    uint period;
    uint count;

public:
    bool loop(void);
    void reset(void) { this->count = 0; }
};

#endif // __PERIOD__
