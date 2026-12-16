// ai-screensaver-idle: tiny Wayland client for ext-idle-notify-v1.
// Usage: ai-screensaver-idle <timeout_ms>
// Prints "idle" when the seat has been idle for timeout_ms and "resumed" on input.
// Uses get_idle_notification (v1), which respects idle inhibitors (e.g. video playback).
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <wayland-client.h>
#include "ext-idle-notify-v1-client-protocol.h"

static struct ext_idle_notifier_v1 *notifier = NULL;
static struct wl_seat *seat = NULL;

static void on_global(void *data, struct wl_registry *reg, uint32_t name, const char *iface, uint32_t version) {
	(void)data;
	if (strcmp(iface, ext_idle_notifier_v1_interface.name) == 0) {
		notifier = wl_registry_bind(reg, name, &ext_idle_notifier_v1_interface, 1);
	} else if (strcmp(iface, wl_seat_interface.name) == 0 && seat == NULL) {
		seat = wl_registry_bind(reg, name, &wl_seat_interface, 1);
	}
	(void)version;
}
static void on_global_remove(void *data, struct wl_registry *reg, uint32_t name) { (void)data; (void)reg; (void)name; }
static const struct wl_registry_listener reg_listener = { on_global, on_global_remove };

static void on_idled(void *data, struct ext_idle_notification_v1 *n) { (void)data; (void)n; printf("idle\n"); fflush(stdout); }
static void on_resumed(void *data, struct ext_idle_notification_v1 *n) { (void)data; (void)n; printf("resumed\n"); fflush(stdout); }
static const struct ext_idle_notification_v1_listener idle_listener = { on_idled, on_resumed };

int main(int argc, char **argv) {
	if (argc < 2) { fprintf(stderr, "usage: %s <timeout_ms>\n", argv[0]); return 2; }
	long ms = strtol(argv[1], NULL, 10);
	if (ms < 1000) ms = 1000;
	struct wl_display *dpy = wl_display_connect(NULL);
	if (!dpy) { fprintf(stderr, "error: cannot connect to Wayland display\n"); return 1; }
	struct wl_registry *reg = wl_display_get_registry(dpy);
	wl_registry_add_listener(reg, &reg_listener, NULL);
	wl_display_roundtrip(dpy);
	if (!notifier) { fprintf(stderr, "error: compositor lacks ext_idle_notifier_v1\n"); return 1; }
	if (!seat) { fprintf(stderr, "error: no wl_seat\n"); return 1; }
	struct ext_idle_notification_v1 *n = ext_idle_notifier_v1_get_idle_notification(notifier, (uint32_t)ms, seat);
	ext_idle_notification_v1_add_listener(n, &idle_listener, NULL);
	printf("ready %ld\n", ms); fflush(stdout);
	while (wl_display_dispatch(dpy) != -1) {}
	fprintf(stderr, "error: Wayland connection closed\n");
	return 1;
}
