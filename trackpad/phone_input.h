#ifndef PHONE_INPUT_H
#define PHONE_INPUT_H
#include <stdbool.h>
#include <SDL3/SDL_events.h>

struct sc_screen;
void phone_input_install(struct sc_screen *screen);
bool phone_input_handle_event(struct sc_screen *screen, const SDL_Event *event);
void phone_input_remove(void);
#endif
