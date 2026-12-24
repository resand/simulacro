// /tmp is shared by every user of the Mac. What Simulacro leaves there is obeyed (commands, mocked responses, the
// camera), so a file counts only when it is a plain file of this same user: not a link, not somebody else's. The
// folder's sticky bit does the rest: nobody can replace a file that is ours.
#import <Foundation/Foundation.h>
#import <sys/stat.h>
#import <unistd.h>

static inline BOOL SMCOwnFile(const char *path, struct stat *info) {
    return lstat(path, info) == 0 && S_ISREG(info->st_mode) && info->st_uid == getuid();
}
