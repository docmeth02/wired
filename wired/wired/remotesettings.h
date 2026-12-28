/* $Id$ */

#ifndef WD_REMOTESETTINGS_H
#define WD_REMOTESETTINGS_H 1

#include <wired/wired.h>

wi_boolean_t						wd_remotesettings_reload(wi_boolean_t *);

uint32_t							wd_remotesettings_reply(void);
uint32_t							wd_remotesettings_change(wi_array_t *, wi_uinteger_t *);

#endif /* WD_REMOTESETTINGS_H */
