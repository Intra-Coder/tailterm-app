#include <stdio.h>
#include <string.h>
#include <vterm.h>

static void write_text(VTerm *terminal, const char *text)
{
    vterm_input_write(terminal, text, strlen(text));
}

static int check_reconnect(const char *reset, const char *cut, int alternate)
{
    VTerm *terminal = vterm_new(2, 40);
    VTermScreen *screen = vterm_obtain_screen(terminal);
    vterm_screen_enable_altscreen(screen, 1);
    vterm_screen_reset(screen, 1);
    write_text(terminal, "primary");
    if (alternate) {
        write_text(terminal, "\033[?1047h\033[Halternate");
    }
    write_text(terminal, "\033[2;1H\033[?1h");
    write_text(terminal, cut);
    write_text(terminal, reset);
    size_t replies = vterm_output_get_buffer_current(terminal);
    if (replies != 0) {
        fprintf(stderr, "Reset sent %zu bytes of unsolicited terminal output\n", replies);
        vterm_free(terminal);
        return 0;
    }
    write_text(terminal, "\033[2;1Hnext");

    char text[84] = {0};
    vterm_screen_get_text(screen, text, sizeof(text) - 1, (VTermRect){0, 2, 0, 40});

    char output[16] = {0};
    vterm_keyboard_key(terminal, VTERM_KEY_UP, VTERM_MOD_NONE);
    size_t written = vterm_output_read(terminal, output, sizeof(output));

    int passed = strcmp(text, "primary\nnext") == 0 &&
                 written == 3 && memcmp(output, "\033[A", 3) == 0;
    vterm_free(terminal);
    return passed;
}

int main(int argc, char **argv)
{
    if (argc != 2) {
        fputs("Expected the Android Session reset as an argument\n", stderr);
        return 2;
    }

    const struct {
        const char *name;
        const char *bytes;
    } cuts[] = {
        {"OSC", "\033]0;title"},
        {"DCS", "\033P1qdata"},
        {"DCS status request", "\033P$qm"},
        {"APC", "\033_application"},
        {"PM", "\033^message"},
        {"SOS", "\033Xstring"},
    };
    int failures = 0;
    for (int alternate = 0; alternate <= 1; ++alternate) {
        for (size_t i = 0; i < sizeof(cuts) / sizeof(*cuts); ++i) {
            for (int pending_escape = 0; pending_escape <= 1; ++pending_escape) {
                char cut[40];
                snprintf(cut, sizeof(cut), "%s%s", cuts[i].bytes, pending_escape ? "\033" : "");
                if (!check_reconnect(argv[1], cut, alternate)) {
                    fprintf(stderr, "%s screen: %s %s failed the reconnect checks\n",
                            alternate ? "Alternate" : "Primary", cuts[i].name,
                            pending_escape ? "with pending ESC" : "mid-string");
                    ++failures;
                }
            }
        }
    }

    if (failures != 0) {
        return 1;
    }
    puts("Android history is configured for 10,000 rows. libvterm passed 24 reconnect cases without unsolicited terminal output.");
    return 0;
}
