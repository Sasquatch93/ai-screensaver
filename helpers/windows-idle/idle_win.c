/* Windows idle-time helper for the screensaver app.
 * Prints the milliseconds since the last keyboard/mouse input (GetLastInputInfo)
 * once per second as "idle <ms>". Exits when stdin closes (parent app gone) or on "quit".
 * Build (no Visual Studio needed): zig cc -target x86_64-windows-gnu -O2 -s -o aiss-idle.exe idle_win.c
 */
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <stdio.h>
#include <string.h>

static volatile LONG g_quit = 0;

static DWORD WINAPI stdin_watch(LPVOID arg) {
    (void)arg;
    char buf[256];
    while (fgets(buf, sizeof buf, stdin)) {
        if (strncmp(buf, "quit", 4) == 0) break;
    }
    InterlockedExchange(&g_quit, 1);
    return 0;
}

int main(int argc, char **argv) {
    int once = (argc > 1 && strcmp(argv[1], "--once") == 0);
    if (!once) CreateThread(NULL, 0, stdin_watch, NULL, 0, NULL);
    for (;;) {
        LASTINPUTINFO li;
        li.cbSize = sizeof li;
        if (GetLastInputInfo(&li)) {
            DWORD now = GetTickCount();
            printf("idle %lu\n", (unsigned long)(now - li.dwTime));
        } else {
            printf("error %lu\n", (unsigned long)GetLastError());
        }
        fflush(stdout);
        if (once) return 0;
        for (int i = 0; i < 10 && !g_quit; i++) Sleep(100);
        if (g_quit) return 0;
    }
}
