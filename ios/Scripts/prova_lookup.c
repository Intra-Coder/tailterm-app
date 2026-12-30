// Runs in the simulator with the same hints as SystemResolver.
#include <arpa/inet.h>
#include <netdb.h>
#include <sys/socket.h>
#include <unistd.h>

int main(void) {
    struct addrinfo hints = {0}, *answers = NULL;
    hints.ai_family = AF_UNSPEC;
    hints.ai_socktype = SOCK_STREAM;
    if (getaddrinfo("acorn", NULL, &hints, &answers) || !answers) return 1;
    struct in_addr expected;
    inet_pton(AF_INET, "100.64.0.1", &expected);
    for (struct addrinfo *entry = answers; entry; entry = entry->ai_next) {
        if (entry->ai_family != AF_INET) return 2;
        struct sockaddr_in *address = (struct sockaddr_in *)entry->ai_addr;
        if (address->sin_addr.s_addr != expected.s_addr) return 3;
    }
    struct sockaddr_in target = *(struct sockaddr_in *)answers->ai_addr;
    freeaddrinfo(answers);
    target.sin_port = htons(22);
    int fd = socket(AF_INET, SOCK_STREAM, 0);
    if (fd < 0 || connect(fd, (struct sockaddr *)&target, sizeof target)) return 4;
    close(fd);
    return 0;
}
