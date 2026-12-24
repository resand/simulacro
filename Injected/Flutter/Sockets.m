// The simulated network, for Dart: it opens its connections with `connect` and never goes through URLSession. Only the
// calls that come from Flutter's engine are touched. See Flutter.h.
#import "Flutter.h"
#import <dlfcn.h>
#import <fcntl.h>
#import <netinet/in.h>
#import <sys/socket.h>

void SMCMode(int *latency, int *kbps, int *failures); // Network.m

#define SMC_LINES 1024
/// Where each slowed connection really goes, by its number: Dart asks, and what it holds is one end of a pair.
static struct sockaddr_storage gPeers[SMC_LINES];

static BOOL SMCFromFlutter(void *caller) {
    Dl_info from;
    return SMCIsFlutter() && dladdr(caller, &from) && from.dli_fname && strstr(from.dli_fname, "/Flutter.framework/");
}

/// Carries one way of a connection: the wait before each turn of the conversation (what comes after a silence), then
/// as many bytes a second as the mode says. The mode is read as it goes: back to normal, an open connection is too.
static void SMCCarry(int from, int to, BOOL waits) {
    static const size_t size = 16 * 1024;
    char *piece = malloc(size);
    ssize_t count;
    CFAbsoluteTime last = 0;
    while ((count = read(from, piece, size)) > 0) {
        int latency, kbps, failures;
        SMCMode(&latency, &kbps, &failures);
        if (waits && latency > 0 && CFAbsoluteTimeGetCurrent() - last > 0.05) usleep((useconds_t)latency * 1000);
        if (kbps > 0) usleep((useconds_t)MIN(count * 1000000LL / (kbps * 1024LL), 60000000LL));
        for (ssize_t sent = 0; sent < count;) {
            ssize_t now = write(to, piece + sent, (size_t)(count - sent));
            if (now <= 0) goto done;
            sent += now;
        }
        last = CFAbsoluteTimeGetCurrent();
    }
done:
    free(piece);
    shutdown(from, SHUT_RD);
    shutdown(to, SHUT_WR);
}

/// Puts one end of a pair where Dart has its connection, and carries what goes through the other to the real one.
/// Nothing is opened that could be reached from outside the app.
static BOOL SMCSlowDown(int line, const struct sockaddr *address, socklen_t length) {
    int pair[2], yes = 1;
    if (line < 0 || line >= SMC_LINES || length > sizeof gPeers[0] || socketpair(AF_UNIX, SOCK_STREAM, 0, pair) != 0) return NO;
    int real = dup(line);
    fcntl(pair[0], F_SETFL, fcntl(line, F_GETFL)); // Dart's never block
    if (real < 0 || dup2(pair[0], line) < 0) { close(real); close(pair[0]); close(pair[1]); return NO; }
    close(pair[0]);
    fcntl(line, F_SETFD, FD_CLOEXEC);
    fcntl(real, F_SETFL, fcntl(real, F_GETFL) & ~O_NONBLOCK);
    for (int each = 0; each < 3; each++) setsockopt((int[]){line, real, pair[1]}[each], SOL_SOCKET, SO_NOSIGPIPE, &yes, sizeof yes);
    memset(&gPeers[line], 0, sizeof gPeers[line]);
    memcpy(&gPeers[line], address, length);
    gPeers[line].ss_len = (uint8_t)length; // Dart leaves it at zero
    struct sockaddr_storage peer = gPeers[line];
    int inside = pair[1];
    // Threads of their own: they spend their life waiting, and would use up the ones the app shares.
    [NSThread detachNewThreadWithBlock:^{
        if (connect(real, (const struct sockaddr *)&peer, length) == 0) {
            dispatch_semaphore_t sent = dispatch_semaphore_create(0);
            [NSThread detachNewThreadWithBlock:^{ SMCCarry(inside, real, YES); dispatch_semaphore_signal(sent); }];
            SMCCarry(real, inside, NO);
            dispatch_semaphore_wait(sent, DISPATCH_TIME_FOREVER);
        }
        close(real);
        close(inside);
    }];
    return YES;
}

// ponytail: only connections started while the mode is on; one already open goes on as it was until Dart closes it,
// fifteen seconds after its last request.
static int SMCConnect(int line, const struct sockaddr *address, socklen_t length) {
    if (address && (address->sa_family == AF_INET || address->sa_family == AF_INET6) && SMCFromFlutter(__builtin_return_address(0))) {
        int latency, kbps, failures, kind = 0;
        socklen_t size = sizeof kind;
        SMCMode(&latency, &kbps, &failures);
        if (failures > 0 && (int)arc4random_uniform(100) < failures) { errno = ENETUNREACH; return -1; }
        getsockopt(line, SOL_SOCKET, SO_TYPE, &kind, &size);
        if ((latency > 0 || kbps > 0) && kind == SOCK_STREAM && SMCSlowDown(line, address, length)) return 0;
    }
    return connect(line, address, length);
}

/// What Dart is told about a slowed connection: where it goes, and an address of the same kind for its own end.
static BOOL SMCTold(int line, struct sockaddr *address, socklen_t *length, BOOL peer) {
    if (line < 0 || line >= SMC_LINES || !address || !length || address->sa_family != AF_UNIX || !gPeers[line].ss_family) return NO;
    struct sockaddr_storage told = gPeers[line];
    if (!peer) {
        told = (struct sockaddr_storage){.ss_len = told.ss_len, .ss_family = told.ss_family};
        // Never zero, which Dart takes for a failed connection. In the same place for both kinds of address.
        ((struct sockaddr_in *)&told)->sin_port = htons((uint16_t)(49152 + line));
    }
    memcpy(address, &told, MIN(*length, told.ss_len));
    *length = told.ss_len;
    return YES;
}
static int SMCPeerName(int line, struct sockaddr *address, socklen_t *length) {
    socklen_t room = length ? *length : 0;
    int answer = getpeername(line, address, length);
    if (answer == 0 && SMCFromFlutter(__builtin_return_address(0)) && SMCTold(line, address, &room, YES)) *length = room;
    return answer;
}
static int SMCSocketName(int line, struct sockaddr *address, socklen_t *length) {
    socklen_t room = length ? *length : 0;
    int answer = getsockname(line, address, length);
    if (answer == 0 && SMCFromFlutter(__builtin_return_address(0)) && SMCTold(line, address, &room, NO)) *length = room;
    return answer;
}

/// The settings of TCP and IP mean nothing to a pair: taken as done, or Dart gives up the connection.
static int SMCSetOption(int line, int level, int name, const void *value, socklen_t length) {
    int answer = setsockopt(line, level, name, value, length), error = errno;
    if (answer == 0 || level == SOL_SOCKET || !SMCFromFlutter(__builtin_return_address(0))) return answer;
    struct sockaddr_storage own = {0};
    socklen_t size = sizeof own;
    if (getsockname(line, (struct sockaddr *)&own, &size) == 0 && own.ss_family == AF_UNIX) return 0;
    errno = error;
    return answer;
}

__attribute__((used, section("__DATA,__interpose"))) static struct { const void *with, *instead; } gInterpose[] = {
    {(const void *)SMCConnect, (const void *)connect},
    {(const void *)SMCPeerName, (const void *)getpeername},
    {(const void *)SMCSocketName, (const void *)getsockname},
    {(const void *)SMCSetOption, (const void *)setsockopt},
};
