#ifndef FLUTTER_PLUGIN_RIVE_NATIVE_POINTER_LOCK_H_
#define FLUTTER_PLUGIN_RIVE_NATIVE_POINTER_LOCK_H_

#include <gtk/gtk.h>

// The view whose window the pointer locks to. Null until given, and every
// lock is refused meanwhile.
void rive_pointer_lock_set_view(GtkWidget* view);

#endif
