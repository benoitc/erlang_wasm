/* A capability-safe file API for WASI path resolution.
 *
 * This NIF exists for one reason: Erlang exposes neither openat() nor
 * O_NOFOLLOW, so a path resolved in Erlang and then opened in Erlang has a
 * window between the two in which a component can be replaced with a symlink.
 * filelib:safe_relative_path/2 closes every lexical and static symlink
 * escape, but it cannot close that race.
 *
 * The fix is to never resolve a name twice: walk the path one component at a
 * time with openat(..., O_NOFOLLOW) relative to the previously opened
 * directory, so each name is resolved exactly once, by the kernel, and no
 * symlink is ever followed.
 *
 * That requires owning the descriptor, which is why this is six functions and
 * not one: a NIF returning a raw fd would be useless, because Erlang's file
 * module cannot adopt one.
 *
 * Scope discipline: no WebAssembly semantics cross this boundary. Capability
 * decisions and rights masking stay in Erlang, and so does the choice of which
 * WASI errno a guest sees; what crosses is a POSIX error *name*, because only
 * <errno.h> knows which number means which name on this platform. Every call
 * is O(1) or bounded by an explicit length, and everything runs on a dirty I/O
 * scheduler because file I/O blocks.
 */

#include <erl_nif.h>
#include <fcntl.h>
#include <unistd.h>
#include <errno.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/time.h>
#include <dirent.h>
#include <stdlib.h>
#include <limits.h>
#include <stdint.h>

#ifndef O_DIRECTORY
#define O_DIRECTORY 0
#endif

/* Reads and writes are chunked so a single call cannot occupy a scheduler for
 * an unbounded time even on a dirty thread. */
#define MAX_IO_CHUNK (1024 * 1024)
#define MAX_PATH_LEN 4096

/* Not an errno. The path walk uses it for its own refusals so that "the
 * sandbox said no" and a real EACCES from the host stay distinguishable. */
#define E_REFUSED (-1)

/* A `fd_readdir' entry is a 21-byte header (`dircookie', `d_ino', `d_namlen',
 * `d_type') padded to 24, then the name, matching what the WASI layer packs. */
#define DIRENT_HDR 24

/* WASI preview 1 filetypes, so the NIF can answer `d_type' without a round trip
 * through Erlang for every entry. */
#define WT_UNKNOWN 0
#define WT_BLOCK 1
#define WT_CHAR 2
#define WT_DIR 3
#define WT_REG 4
#define WT_SOCK_DGRAM 5
#define WT_SOCK_STREAM 6
#define WT_SYMLINK 7

static ErlNifResourceType *FILE_RES = NULL;

/* One lock per handle.
 *
 * Every operation used to test h->fd >= 0 and then use it, with nothing
 * between the test and the use. Two Erlang processes sharing a descriptor is
 * ordinary -- a guest hands one to an agent, a worker times out and something
 * closes -- and the interleaving is a use-after-close, not a crash: close(7)
 * returns the number to the kernel, the next open in any thread of the VM gets
 * 7 back, and the read in flight reads whatever that is. A WASI guest asks for
 * one file and is handed the contents of another.
 *
 * The lock is held across the syscall, so two reads of one handle serialise.
 * That is the right trade here: descriptors are per-instance and rarely shared,
 * and the alternative is duplicating the descriptor per call, which costs more
 * than the contention it avoids. The two places where the syscall really can
 * be long -- walking a path and reading a directory -- duplicate instead, so
 * they hold the lock only for the dup. */
typedef struct {
    ErlNifMutex *lock;
    int fd;
    int is_dir;
    /* Bounded `fd_readdir' state, under `lock'. `dirp' is opened lazily on the
     * first read and reused, so a listing does not rescan the whole directory on
     * every call. The cookie a guest passes back is a `telldir' offset on this
     * same stream. */
    DIR *dirp;
    /* The cookie `readdir_batch' left the stream at, so the batch after it
     * reads on without a seek; 0 when the stream is anywhere else. */
    uint64_t batch_at;
} file_handle;

static void file_dtor(ErlNifEnv *env, void *obj) {
    file_handle *h = (file_handle *)obj;
    (void)env;
    /* The destructor runs when the last reference is gone, so nothing can be
     * inside a NIF holding this handle: a NIF's pointer comes from a term in
     * its own environment, which keeps the resource alive for the whole call.
     * ERTS orders this after every such call by its own reference count, in
     * atomics ThreadSanitizer cannot see. Each call left through an unlock of
     * `lock', so taking it once here, which nobody can be holding, makes the
     * same order visible to the sanitizer, as the memory NIF's destructor
     * does.
     *
     * The garbage collector is the last line of defence: an Erlang process
     * that drops a handle without closing it must not leak a descriptor. */
    if (h->lock) {
        enif_mutex_lock(h->lock);
        enif_mutex_unlock(h->lock);
    }
    if (h->dirp) { closedir(h->dirp); h->dirp = NULL; }
    if (h->fd >= 0) { close(h->fd); h->fd = -1; }
    if (h->lock) { enif_mutex_destroy(h->lock); h->lock = NULL; }
}

/* Every field is set before the resource can be released, because releasing it
 * runs the destructor and the destructor reads all of them. */
static file_handle *new_handle(int fd, int is_dir) {
    file_handle *h = enif_alloc_resource(FILE_RES, sizeof(file_handle));
    if (!h) return NULL;
    h->lock = NULL;
    h->fd = fd;
    h->is_dir = is_dir;
    h->dirp = NULL;
    h->batch_at = 0;
    h->lock = enif_mutex_create("wasi_file");
    if (!h->lock) {
        /* The descriptor stays the caller's. Both failures return NULL and
         * every caller closes `fd` on NULL, so the destructor must not close
         * it too: by the second close the number may already belong to
         * another thread's file. */
        h->fd = -1;
        enif_release_resource(h);
        return NULL;
    }
    return h;
}

/* Take the lock and check the descriptor in one step. Answers 0 when the
 * handle is open and the caller holds the lock, EBADF otherwise with the lock
 * released. */
static int handle_lock(file_handle *h) {
    enif_mutex_lock(h->lock);
    if (h->fd < 0) { enif_mutex_unlock(h->lock); return EBADF; }
    return 0;
}

/* An errno by name, not by number.
 *
 * The number is meaningless outside this translation unit: ENOTEMPTY is 66 on
 * darwin and 39 on Linux, ELOOP is 62 and 40, and 63 is ENAMETOOLONG on one and
 * ENOSR on the other. Erlang had a single table of raw numbers and so was wrong
 * on whichever platform it was not written against, and everything it did not
 * recognise became EIO: ENOTEMPTY, EPERM and EBADF all reached the guest as
 * "I/O error".
 *
 * Only <errno.h> can do this correctly, so it does it here. The names are the
 * same atoms `file:' answers, which is what `wasi_fs:map_posix/1' already maps,
 * so both backends now go through one table instead of two.
 *
 * This does not put WASI semantics in C. The atom is a POSIX error name; which
 * WASI errno a guest sees is still decided in Erlang. */
static const char *errno_name(int e) {
    switch (e) {
    case EACCES:       return "eacces";
    case EAGAIN:       return "eagain";
    case EBADF:        return "ebadf";
    case EBUSY:        return "ebusy";
    case EEXIST:       return "eexist";
    case EFAULT:       return "efault";
    case EFBIG:        return "efbig";
    case EINVAL:       return "einval";
    case EIO:          return "eio";
    case EISDIR:       return "eisdir";
    case ELOOP:        return "eloop";
    case EMFILE:       return "emfile";
    case ENAMETOOLONG: return "enametoolong";
    case ENFILE:       return "enfile";
    case ENOENT:       return "enoent";
    case ENOMEM:       return "enomem";
    case ENOSPC:       return "enospc";
    case ENOSYS:       return "enosys";
    case ENOTDIR:      return "enotdir";
    case ENOTEMPTY:    return "enotempty";
    case ENOTSUP:      return "enotsup";
#if defined(EOPNOTSUPP) && EOPNOTSUPP != ENOTSUP
    /* One number on Linux, two on macOS, where some filesystems answer this
     * one for the same refusal. */
    case EOPNOTSUPP:   return "enotsup";
#endif
    case ENXIO:        return "enxio";
    case EPERM:        return "eperm";
    case EPIPE:        return "epipe";
    case EROFS:        return "erofs";
    case ESPIPE:       return "espipe";
    case EXDEV:        return "exdev";
    /* Everything else keeps its shape rather than being flattened, so an
     * unmapped error is visible as itself in a report. */
    default:           return NULL;
    }
}

/* A guest path is bytes with a length. Copied into a C string, the first NUL
 * would end it, and the call would act on the shorter name: "made\0suffix"
 * made "made". wasi_fs refuses one before it calls here; this is where the
 * truncation would happen, so it does not trust that. */
static int has_nul(const ErlNifBinary *b) {
    return memchr(b->data, 0, b->size) != NULL;
}

static ERL_NIF_TERM mk_errno(ErlNifEnv *env, int e) {
    /* Not an errno: the walk refused this path. Distinct from any host error,
     * because "you may not name that" and "the OS said no" are different
     * answers and a guest can act on the difference. */
    if (e == E_REFUSED)
        return enif_make_tuple2(env, enif_make_atom(env, "error"),
                                enif_make_atom(env, "enotcapable"));
    const char *name = errno_name(e);
    ERL_NIF_TERM reason = name ? enif_make_atom(env, name)
                               : enif_make_tuple2(env,
                                     enif_make_atom(env, "unknown_errno"),
                                     enif_make_int(env, e));
    return enif_make_tuple2(env, enif_make_atom(env, "error"), reason);
}

static ERL_NIF_TERM mk_ok(ErlNifEnv *env, ERL_NIF_TERM v) {
    return enif_make_tuple2(env, enif_make_atom(env, "ok"), v);
}

/* Walk a relative path one component at a time.
 *
 * Each component is opened with O_NOFOLLOW relative to the previous directory
 * descriptor, so each name is resolved exactly once, by the kernel, and nothing
 * between the check and the use can substitute a component. That is the whole
 * reason this NIF exists.
 *
 * O_NOFOLLOW makes a symlink *fail* rather than be followed, so following one
 * is done here, deliberately, rather than by the kernel: read the link, walk
 * its text under the same rules, and continue from the result. A link is
 * therefore worth exactly what a literal path would be worth, and no more.
 *
 * Containment is a depth counter rather than a ban.
 *
 * ".." used to be refused outright. Preview 1 allows it as long as it stays
 * inside the preopen, and ordinary programs produce it, so it is permitted
 * while the depth is above zero and refused at zero. A path can go up and back
 * down and can never reach the root's parent: depth counts components consumed
 * below the preopen, and a symlink's text is walked from the directory it sits
 * in with that same counter.
 *
 * The counter alone trusted the tree not to move while it was walked. Another
 * agent on the same preopen renaming an ancestor of the directory a walk was
 * in moved that directory up, and the ".." the counter still allowed then
 * left the preopen. So the walk records the identity (device and inode) of
 * each directory it enters, and a ".." is followed only when it lands on the
 * directory the walk came down from; any other answer is a tree that moved
 * under the walk, and is refused.
 *
 * Refusals by this walk are E_REFUSED, not an errno. Borrowing EACCES for them
 * meant a real EACCES from the host and "the sandbox said no" arrived at the
 * guest as the same code.
 */
/* Eight links in one resolution, counted across all of it. Counted per level
 * of nesting, as it was, a link whose text names other links many times over
 * multiplied: 2,048 components that each name a link to ".", named 2,048
 * times by another, is four million hops within a budget of two. Eight in
 * all also bounds the recursion, which holds a path and a link's text on the
 * stack at each level. */
#define MAX_SYMLINKS 8
/* And at most this many components in one resolution, links' text included:
 * eight links of up to 2,048 components each is still a long walk. */
#define MAX_STEPS 4096

typedef struct {
    dev_t dev;
    ino_t ino;
} ident_t;

/* Room for this many levels in the walk itself; a deeper walk moves them to
 * the heap. */
#define WALK_INLINE 64

/* One resolution, from its first component to its last: the links and
 * components it may still take, how far below its root it is, and the
 * identity of the directory it entered at each depth, `up[0]' the root. */
typedef struct {
    int links;
    int steps;
    int depth;
    int cap;
    ident_t *up;
    ident_t inl[WALK_INLINE];
} walk_t;

static int walk_from(walk_t *w, int dirfd, const char *path, int flags,
                     mode_t mode, int follow_final, int *out_fd);

/* A resolution beneath `root': 0, or an errno. */
static int walk_init(walk_t *w, int root) {
    struct stat st;
    if (fstat(root, &st) != 0) return errno;
    w->links = MAX_SYMLINKS;
    w->steps = MAX_STEPS;
    w->depth = 0;
    w->cap = WALK_INLINE;
    w->up = w->inl;
    w->up[0].dev = st.st_dev;
    w->up[0].ino = st.st_ino;
    return 0;
}

static void walk_done(walk_t *w) {
    if (w->up != w->inl) enif_free(w->up);
}

/* `fd' is the directory one level down: remember what it is. The depth
 * cannot pass MAX_STEPS, since each step goes down one level at most. */
static int descend(walk_t *w, int fd) {
    struct stat st;
    if (fstat(fd, &st) != 0) return errno;
    if (w->depth + 1 >= w->cap) {
        int cap = w->cap * 2;
        ident_t *up = enif_alloc((size_t)cap * sizeof *up);
        if (!up) return ENOMEM;
        memcpy(up, w->up, (size_t)w->cap * sizeof *up);
        walk_done(w);
        w->up = up;
        w->cap = cap;
    }
    w->depth++;
    w->up[w->depth].dev = st.st_dev;
    w->up[w->depth].ino = st.st_ino;
    return 0;
}

/* Open one component, following it if it turns out to be a symlink.
 *
 * `cur' sits at the walk's depth, which is what "." and ".." are counted
 * against. On success the caller owns *out_fd and the walk's depth is where
 * *out_fd is.
 */
/* `may_follow' is what `LOOKUPFLAGS_SYMLINK_FOLLOW' decides for the final
 * component. Intermediate components are always followed, which is what a path
 * means; only the thing at the end is a choice, and Preview 1 gives it to the
 * caller. Refusing to follow answers ELOOP, which is what the guest is looking
 * for: `nofollow_errors' and `dangling_symlink' both assert it. */
static int step(walk_t *w, int cur, const char *comp, int oflags, mode_t mode,
                int may_follow, int *out_fd) {
    if (w->steps-- <= 0) return ELOOP;
    if (strcmp(comp, ".") == 0) {
        int fd = openat(cur, ".", O_RDONLY | O_DIRECTORY);
        if (fd < 0) return errno;
        *out_fd = fd;
        return 0;
    }
    if (strcmp(comp, "..") == 0) {
        /* At the root there is no parent inside the capability. */
        if (w->depth == 0) return E_REFUSED;
        int fd = openat(cur, "..", O_RDONLY | O_DIRECTORY);
        if (fd < 0) return errno;
        struct stat st;
        if (fstat(fd, &st) != 0) { int e = errno; close(fd); return e; }
        const ident_t *was = &w->up[w->depth - 1];
        if (st.st_dev != was->dev || st.st_ino != was->ino) {
            close(fd);
            return E_REFUSED;
        }
        w->depth--;
        *out_fd = fd;
        return 0;
    }

    int fd = openat(cur, comp, oflags, mode);
    if (fd >= 0) {
        int e = descend(w, fd);
        if (e != 0) { close(fd); return e; }
        *out_fd = fd;
        return 0;
    }

    /* ELOOP is O_NOFOLLOW's way of saying "that is a symlink". ENOTDIR is the
     * same answer when the caller also asked for O_DIRECTORY, and ENXIO on
     * some systems; anything else is a real failure. */
    int e = errno;
    if (e != ELOOP && e != ENOTDIR && e != ENXIO) return e;
    if (!may_follow) return ELOOP;
    if (w->links <= 0) return ELOOP;

    char target[MAX_PATH_LEN];
    ssize_t len = readlinkat(cur, comp, target, sizeof(target) - 1);
    if (len < 0) {
        /* Not a symlink after all, so the original error stands. */
        return e;
    }
    w->links--;
    target[len] = '\0';
    /* An absolute link target is refused for the same reason an absolute guest
     * path is: resolving it against the preopen would silently mean something
     * other than what it says. */
    if (target[0] == '/') return E_REFUSED;

    /* The link's text, from the directory the link sits in, at the same depth.
     * The last component of the target is what the caller asked for, so it
     * carries the caller's flags. The depth it leaves is the real one: a link
     * that resolves to the same directory or higher leaves the walk at its
     * depth or above. */
    return walk_from(w, cur, target, oflags, mode, 1, out_fd);
}

/* `path' relative to `dirfd', which sits at the walk's depth. */
static int walk_from(walk_t *w, int dirfd, const char *path, int flags,
                     mode_t mode, int follow_final, int *out_fd) {
    char buf[MAX_PATH_LEN];
    size_t n = strlen(path);
    if (n == 0) return EINVAL;
    if (n >= sizeof(buf)) return ENAMETOOLONG;
    /* An absolute path is refused rather than reinterpreted. strtok_r would
     * otherwise strip the leading slash and resolve "/etc/passwd" against the
     * preopen, which is safe but silently means something else than the caller
     * asked for. Refusing keeps the capability model legible. */
    if (path[0] == '/') return E_REFUSED;
    memcpy(buf, path, n + 1);

    int cur = dirfd;
    int cur_owned = 0;
    char *save = NULL;
    char *comp = strtok_r(buf, "/", &save);

    while (comp) {
        char *next = strtok_r(NULL, "/", &save);
        int last = (next == NULL);
        int oflags = last ? (flags | O_NOFOLLOW)
                          : (O_RDONLY | O_DIRECTORY | O_NOFOLLOW);
        int fd;
        int rc = step(w, cur, comp, oflags, mode, last ? follow_final : 1,
                      &fd);
        if (cur_owned) close(cur);
        if (rc != 0) return rc;
        cur = fd;
        cur_owned = 1;
        comp = next;
    }
    if (!cur_owned) return EINVAL;               /* path was "." or empty */
    *out_fd = cur;
    return 0;
}

static int walk_open(int dirfd, const char *path, int flags, mode_t mode,
                     int follow_final, int *out_fd) {
    walk_t w;
    int e = walk_init(&w, dirfd);
    if (e != 0) return e;
    e = walk_from(&w, dirfd, path, flags, mode, follow_final, out_fd);
    walk_done(&w);
    return e;
}

/* Walk to the *parent* of the last component, leaving that component unopened.
 *
 * Same discipline as walk_open. What differs is the end. An operation like
 * unlink or mkdir acts on a name inside a directory rather than on an open
 * file, so the walk stops one short and hands back the directory and the name
 * to act on. The `*at' call that follows is one syscall against a descriptor
 * nobody can substitute, which is what closes the window between checking a
 * path and acting on it.
 *
 * The last component is never followed here even if it is a symlink, and that
 * is right: unlink, rmdir and rename act on the link itself, not on what it
 * points at.
 *
 * With no component before the last, the parent is `dirfd' itself, handed
 * back with `*out_owned' 0.
 */
static int walk_parent_in(walk_t *w, int dirfd, const char *path, char *buf,
                          size_t buflen, int *out_fd, int *out_owned,
                          char **out_name) {
    size_t n = strlen(path);
    if (n == 0) return EINVAL;
    if (n >= buflen) return ENAMETOOLONG;
    if (path[0] == '/') return E_REFUSED;
    memcpy(buf, path, n + 1);

    int cur = dirfd, owned = 0;
    char *save = NULL, *last = NULL;
    char *comp = strtok_r(buf, "/", &save);

    while (comp) {
        char *next = strtok_r(NULL, "/", &save);
        if (next == NULL) { last = comp; break; }
        int fd;
        int rc = step(w, cur, comp, O_RDONLY | O_DIRECTORY | O_NOFOLLOW, 0, 1,
                      &fd);
        if (owned) close(cur);
        if (rc != 0) return rc;
        cur = fd;
        owned = 1;
        comp = next;
    }
    /* A path naming no component, "." or "/./", is the directory itself, and
     * asking about it is ordinary: `std::fs::read_dir` stats "." before it
     * lists anything. Refusing it made the whole listing come back empty. The
     * name is handed on as "." so `fstatat' answers about the directory, and
     * the operations that must not touch it -- mkdir, unlink, rmdir -- are
     * refused by the kernel rather than by a rule of ours. */
    static char dot[] = ".";
    if (last == NULL) last = dot;
    /* ".." as the final component would act on the parent by name, which the
     * depth counter cannot see. It is only ever the directory itself that is
     * meant, and `step' has already enforced containment for everything before
     * it, so this is refused rather than reinterpreted. */
    if (last[0] == '.' && last[1] == '.' && last[2] == '\0') {
        if (owned) close(cur);
        return E_REFUSED;
    }
    *out_fd = cur;
    *out_owned = owned;
    *out_name = last;
    return 0;
}

static int walk_parent(int dirfd, const char *path, char *buf, size_t buflen,
                       int *out_fd, int *out_owned, char **out_name) {
    walk_t w;
    int e = walk_init(&w, dirfd);
    if (e != 0) return e;
    e = walk_parent_in(&w, dirfd, path, buf, buflen, out_fd, out_owned,
                       out_name);
    walk_done(&w);
    return e;
}

/* Resolve to the anchored parent and final name a FOLLOW operation should act
 * on, following the final component's symlink chain under the walk's own
 * budget and depth rather than handing it to the kernel.
 *
 * `path_filestat_get`/`set_times` with the follow flag would otherwise pass the
 * final name to `fstatat`/`utimensat` with `flags == 0`, and the kernel would
 * follow a relative final symlink out of the preopen. This walks the chain the
 * same way `step` walks the rest of a path, in the same resolution: an
 * absolute target is refused, a target that steps up out of the preopen is
 * refused by the depth counter, and every link counts against the one budget.
 * The caller then acts with `AT_SYMLINK_NOFOLLOW`, so a name swapped for a
 * symlink after this returns is operated on as the link itself.
 *
 * `*out_name` points into `buf` or into `nbuf`, both the caller's and both
 * `buflen` long, so it is valid for as long as the caller's buffers are. It
 * pointed into a buffer of this function's own, gone once it returned, and the
 * caller passed that to `fstatat`/`utimensat`: whether the name survived
 * depended on what ran in between. */
static int resolve_final(int base, const char *path, char *buf, char *nbuf,
                         size_t buflen, int *out_fd, int *out_owned,
                         char **out_name) {
    int pfd, owned;
    char *name;
    walk_t ws, *w = &ws;
    int e = walk_init(w, base);
    if (e != 0) return e;
    e = walk_parent_in(w, base, path, buf, buflen, &pfd, &owned, &name);
    if (e != 0) { walk_done(w); return e; }

    char link[MAX_PATH_LEN];
    for (;;) {
        ssize_t n = readlinkat(pfd, name, link, sizeof(link) - 1);
        if (n < 0) {
            /* Not a symlink (EINVAL), or does not exist yet: this is the name
             * to act on. The caller's NOFOLLOW `*at' call reports any real
             * error. */
            *out_fd = pfd; *out_owned = owned; *out_name = name;
            walk_done(w);
            return 0;
        }
        if (w->links-- <= 0) { e = ELOOP; break; }
        link[n] = '\0';
        if (link[0] == '/') { e = E_REFUSED; break; }
        /* The target is relative to the directory the link sits in.
         * `readlinkat' above has already read `name', so reusing `nbuf' for
         * the new parent name is safe. `walk_parent_in' resolves intermediate
         * links and refuses a `..' that would leave the preopen. */
        int npfd, nowned;
        char *nname;
        e = walk_parent_in(w, pfd, link, nbuf, buflen, &npfd, &nowned, &nname);
        if (e != 0) break;
        /* A target with no directory in it names a sibling of the link, and
         * its parent is `pfd' itself, handed back unowned: still ours to close
         * if it was. Closing it there and then using it was an operation on
         * a closed descriptor, or on whatever another thread had opened in
         * its place. */
        if (nowned) {
            if (owned) close(pfd);
            pfd = npfd;
            owned = 1;
        }
        name = nname;
    }
    if (owned) close(pfd);
    walk_done(w);
    return e;
}

/* A check build (`-DWASM_NIF_STACK_CHECK -O0 -fno-inline`, the CI job "NIF
 * checks") overwrites the stack a resolution has just returned from, before
 * its result is used. A result left pointing into the resolution's own frame is then
 * garbage, and the operation fails every time rather than on whichever
 * machine happens to reuse that stack. Nothing else finds it: the pointer is
 * only ever read by the system call it is passed to, which a sanitizer does
 * not watch. */
#ifdef WASM_NIF_STACK_CHECK
static void __attribute__((noinline)) scrub_stack(void) {
    volatile char junk[4 * MAX_PATH_LEN];
    memset((char *)junk, 0x5a, sizeof(junk));
}
#else
#define scrub_stack() ((void)0)
#endif

/* A directory handle's descriptor, duplicated under its lock. The copy is
 * ours, so it cannot be closed underneath a walk that takes many syscalls. */
static int dir_dup(file_handle *dir, int *out) {
    int e = handle_lock(dir);
    if (e != 0) return e;
    int fd = dup(dir->fd);
    e = (fd < 0) ? errno : 0;
    enif_mutex_unlock(dir->lock);
    if (e != 0) return e;
    *out = fd;
    return 0;
}

/* Operations that act on a name inside a directory. The code is chosen in
 * Erlang, where the WASI call it serves is; nothing about WebAssembly crosses
 * this boundary. */
#define OP_MKDIR    1
#define OP_UNLINK   2
#define OP_RMDIR    3
#define OP_SYMLINK  4
#define OP_READLINK 5
#define OP_STAT     6
#define OP_SETTIMES 8
#define OP_STAT_FOLLOW 9
#define OP_SETTIMES_FOLLOW 10

/* Timestamps in nanoseconds, which is what the WASI filestat holds.
 *
 * st_atim is POSIX.1-2008; darwin spells the same field st_atimespec and
 * defines _DARWIN_FEATURE_64_BIT_INODE rather than the POSIX name. Both give
 * whole seconds through st_atime, so the fallback below is exact to the second
 * rather than absent. */
#if defined(__APPLE__)
#define STAT_NSEC(st, which) \
    ((ErlNifUInt64)(st)->st_##which##timespec.tv_sec * 1000000000ULL + \
     (ErlNifUInt64)(st)->st_##which##timespec.tv_nsec)
#else
#define STAT_NSEC(st, which) \
    ((ErlNifUInt64)(st)->st_##which##tim.tv_sec * 1000000000ULL + \
     (ErlNifUInt64)(st)->st_##which##tim.tv_nsec)
#endif

/* A mask byte then two 64-bit little-endian second/nanosecond pairs.
 *
 * The mask says which of the two to set; anything unset becomes UTIME_OMIT
 * here rather than in Erlang. UTIME_OMIT is a platform constant, and writing
 * its value on the Erlang side put it in the wrong field on this platform and
 * set the access time to the year 2004. The same argument as the errno names:
 * only <sys/stat.h> knows. */
static int decode_times(ErlNifBinary *arg, struct timespec ts[2]) {
    if (arg->size != 33) return 0;
    const unsigned char *a = arg->data;
    unsigned mask = a[0];
    for (int i = 0; i < 2; i++) {
        if (!(mask & (1u << i))) {
            ts[i].tv_sec = 0;
            ts[i].tv_nsec = UTIME_OMIT;
            continue;
        }
        ErlNifUInt64 sec = 0, nsec = 0;
        for (int b = 7; b >= 0; b--) sec = (sec << 8) | a[1 + i * 16 + b];
        for (int b = 7; b >= 0; b--) nsec = (nsec << 8) | a[1 + i * 16 + 8 + b];
        ts[i].tv_sec = (time_t)sec;
        ts[i].tv_nsec = (long)nsec;
    }
    return 1;
}

/* The type a stat answers, by name: one function, so a directory listing
 * types an entry exactly as `stat' types it. */
static const char *type_of_mode(mode_t m) {
    return S_ISDIR(m) ? "directory"
         : S_ISREG(m) ? "regular"
         : S_ISLNK(m) ? "symlink" : "other";
}

static ERL_NIF_TERM stat_map(ErlNifEnv *env, struct stat *st) {
    const char *type = type_of_mode(st->st_mode);
    ERL_NIF_TERM map = enif_make_new_map(env);
    enif_make_map_put(env, map, enif_make_atom(env, "size"),
                      enif_make_int64(env, (ErlNifSInt64)st->st_size), &map);
    enif_make_map_put(env, map, enif_make_atom(env, "type"),
                      enif_make_atom(env, type), &map);
    /* Every field the WASI filestat carries. They used to stop at size and
     * type, and `wasi_preview1:filestat/2' wrote zero for the rest: two files
     * in one directory reported the same inode, and a guest that set a
     * timestamp and subtracted the value it read back underflowed. */
    enif_make_map_put(env, map, enif_make_atom(env, "inode"),
                      enif_make_uint64(env, (ErlNifUInt64)st->st_ino), &map);
    enif_make_map_put(env, map, enif_make_atom(env, "dev"),
                      enif_make_uint64(env, (ErlNifUInt64)st->st_dev), &map);
    enif_make_map_put(env, map, enif_make_atom(env, "nlink"),
                      enif_make_uint64(env, (ErlNifUInt64)st->st_nlink), &map);
    enif_make_map_put(env, map, enif_make_atom(env, "atim"),
                      enif_make_uint64(env, STAT_NSEC(st, a)), &map);
    enif_make_map_put(env, map, enif_make_atom(env, "mtim"),
                      enif_make_uint64(env, STAT_NSEC(st, m)), &map);
    enif_make_map_put(env, map, enif_make_atom(env, "ctim"),
                      enif_make_uint64(env, STAT_NSEC(st, c)), &map);
    return map;
}

/* path_op(Dir, RelPath, Op, Arg) */
static ERL_NIF_TERM path_op_nif(ErlNifEnv *env, int argc,
                                const ERL_NIF_TERM argv[]) {
    file_handle *dir;
    ErlNifBinary rel, arg;
    int op;
    (void)argc;
    if (!enif_get_resource(env, argv[0], FILE_RES, (void **)&dir) ||
        !enif_inspect_binary(env, argv[1], &rel) ||
        !enif_get_int(env, argv[2], &op) ||
        !enif_inspect_binary(env, argv[3], &arg))
        return enif_make_badarg(env);
    if (rel.size >= MAX_PATH_LEN || arg.size >= MAX_PATH_LEN)
        return mk_errno(env, ENAMETOOLONG);
    /* arg is a symlink's target for OP_SYMLINK, and a name then; for the
     * set-times operations it is packed timestamps, where zeros are data. */
    if (has_nul(&rel) || (op == OP_SYMLINK && has_nul(&arg)))
        return mk_errno(env, EINVAL);

    int base;
    int e = dir_dup(dir, &base);
    if (e != 0) return mk_errno(env, e);

    char path[MAX_PATH_LEN], buf[MAX_PATH_LEN], nbuf[MAX_PATH_LEN];
    memcpy(path, rel.data, rel.size);
    path[rel.size] = '\0';

    int pfd, owned;
    char *name;
    /* A FOLLOW operation resolves the final symlink chain here, under the walk's
     * own budget, then acts NOFOLLOW; every other operation acts on the name as
     * written. */
    if (op == OP_STAT_FOLLOW || op == OP_SETTIMES_FOLLOW)
        e = resolve_final(base, path, buf, nbuf, sizeof(buf), &pfd, &owned,
                          &name);
    else
        e = walk_parent(base, path, buf, sizeof(buf), &pfd, &owned, &name);
    if (e != 0) { close(base); return mk_errno(env, e); }
    scrub_stack();

    ERL_NIF_TERM result;
    int rc = 0;
    switch (op) {
    case OP_MKDIR:
        rc = mkdirat(pfd, name, 0755);
        result = enif_make_atom(env, "ok");
        break;
    case OP_UNLINK:
        rc = unlinkat(pfd, name, 0);
        result = enif_make_atom(env, "ok");
        break;
    case OP_RMDIR:
        rc = unlinkat(pfd, name, AT_REMOVEDIR);
        result = enif_make_atom(env, "ok");
        break;
    case OP_SYMLINK: {
        char target[MAX_PATH_LEN];
        memcpy(target, arg.data, arg.size);
        target[arg.size] = '\0';
        /* The target is data, stored verbatim and never resolved here. What
         * stops it being followed out of the sandbox is that every later walk
         * refuses to follow a symlink at all. */
        rc = symlinkat(target, pfd, name);
        result = enif_make_atom(env, "ok");
        break;
    }
    case OP_READLINK: {
        char link[MAX_PATH_LEN];
        ssize_t n = readlinkat(pfd, name, link, sizeof(link) - 1);
        if (n < 0) { rc = -1; result = enif_make_atom(env, "ok"); break; }
        ERL_NIF_TERM b;
        unsigned char *p = enif_make_new_binary(env, (size_t)n, &b);
        memcpy(p, link, (size_t)n);
        result = mk_ok(env, b);
        break;
    }
    case OP_STAT_FOLLOW:
    case OP_STAT: {
        struct stat st;
        /* Always NOFOLLOW: a no-follow `path_filestat_get' asks about the link
         * itself, and a follow one has already had its final chain resolved by
         * `resolve_final', so `name' is the resolved target and must not be
         * followed a second time by the kernel. */
        rc = fstatat(pfd, name, &st, AT_SYMLINK_NOFOLLOW);
        result = (rc == 0) ? mk_ok(env, stat_map(env, &st))
                           : enif_make_atom(env, "ok");
        break;
    }
    case OP_SETTIMES_FOLLOW:
    case OP_SETTIMES: {
        /* Arg is four 64-bit little-endian words: atime seconds and
         * nanoseconds, then mtime. UTIME_OMIT in the nanoseconds field leaves
         * that stamp alone, which is how the WASI `fstflags' bits are carried
         * across; Erlang builds the pair and this only applies it.
         *
         * Always AT_SYMLINK_NOFOLLOW: `resolve_final' has already resolved a
         * follow operation's final chain, and a no-follow one acts on the link
         * itself. Either way the kernel must not follow `name' again. */
        struct timespec ts[2];
        if (!decode_times(&arg, ts)) {
            if (owned) close(pfd);
            close(base);
            return enif_make_badarg(env);
        }
        rc = utimensat(pfd, name, ts, AT_SYMLINK_NOFOLLOW);
        result = enif_make_atom(env, "ok");
        break;
    }
    default:
        if (owned) close(pfd);
        close(base);
        return enif_make_badarg(env);
    }
    int saved = errno;
    if (owned) close(pfd);
    close(base);
    if (rc < 0) return mk_errno(env, saved);
    return result;
}

#define OP_RENAME 7
#define OP_LINK   8

/* path_op2(Dir1, Rel1, Dir2, Rel2, Op)
 *
 * Rename and link name two places, and each is resolved against its own
 * preopen. Resolving only one would let a module move a file out of the
 * sandbox by naming the destination carelessly. */
static ERL_NIF_TERM path_op2_nif(ErlNifEnv *env, int argc,
                                 const ERL_NIF_TERM argv[]) {
    file_handle *d1, *d2;
    ErlNifBinary r1, r2;
    int op;
    (void)argc;
    if (!enif_get_resource(env, argv[0], FILE_RES, (void **)&d1) ||
        !enif_inspect_binary(env, argv[1], &r1) ||
        !enif_get_resource(env, argv[2], FILE_RES, (void **)&d2) ||
        !enif_inspect_binary(env, argv[3], &r2) ||
        !enif_get_int(env, argv[4], &op))
        return enif_make_badarg(env);
    if (r1.size >= MAX_PATH_LEN || r2.size >= MAX_PATH_LEN)
        return mk_errno(env, ENAMETOOLONG);
    if (has_nul(&r1) || has_nul(&r2))
        return mk_errno(env, EINVAL);

    int b1, b2;
    int e = dir_dup(d1, &b1);
    if (e != 0) return mk_errno(env, e);
    e = dir_dup(d2, &b2);
    if (e != 0) { close(b1); return mk_errno(env, e); }

    char p1[MAX_PATH_LEN], p2[MAX_PATH_LEN], f1[MAX_PATH_LEN], f2[MAX_PATH_LEN];
    memcpy(p1, r1.data, r1.size); p1[r1.size] = '\0';
    memcpy(p2, r2.data, r2.size); p2[r2.size] = '\0';

    int pfd1, own1, pfd2, own2;
    char *n1, *n2;
    e = walk_parent(b1, p1, f1, sizeof(f1), &pfd1, &own1, &n1);
    if (e != 0) { close(b1); close(b2); return mk_errno(env, e); }
    e = walk_parent(b2, p2, f2, sizeof(f2), &pfd2, &own2, &n2);
    if (e != 0) {
        if (own1) close(pfd1);
        close(b1); close(b2);
        return mk_errno(env, e);
    }

    int rc = (op == OP_RENAME) ? renameat(pfd1, n1, pfd2, n2)
           : (op == OP_LINK)   ? linkat(pfd1, n1, pfd2, n2, 0)
           : -2;
    int saved = errno;
    if (own1) close(pfd1);
    if (own2) close(pfd2);
    close(b1); close(b2);
    if (rc == -2) return enif_make_badarg(env);
    if (rc < 0) return mk_errno(env, saved);
    return enif_make_atom(env, "ok");
}

/* open_at(DirHandle | RootPath, RelPath, Flags) */
static ERL_NIF_TERM open_at_nif(ErlNifEnv *env, int argc,
                                const ERL_NIF_TERM argv[]) {
    ErlNifBinary rel;
    file_handle *dir = NULL;
    int dirfd, flags, follow;
    char root[MAX_PATH_LEN];
    (void)argc;

    int dirfd_owned = 0;
    if (enif_get_resource(env, argv[0], FILE_RES, (void **)&dir)) {
        /* Duplicated under the lock rather than walked under it. Walking a
         * path is many syscalls and would serialise every open beneath one
         * preopen; a dup is one, and the copy cannot be closed underneath us
         * because it is ours. */
        int e = handle_lock(dir);
        if (e != 0) return mk_errno(env, e);
        dirfd = dup(dir->fd);
        e = (dirfd < 0) ? errno : 0;
        enif_mutex_unlock(dir->lock);
        if (e != 0) return mk_errno(env, e);
        dirfd_owned = 1;
    } else {
        /* A preopen is named by path exactly once, when it is granted. */
        if (enif_get_string(env, argv[0], root, sizeof(root), ERL_NIF_LATIN1) <= 0)
            return enif_make_badarg(env);
        dirfd = open(root, O_RDONLY | O_DIRECTORY);
        if (dirfd < 0) return mk_errno(env, errno);
        dirfd_owned = 1;
    }
    if (!enif_inspect_binary(env, argv[1], &rel) ||
        !enif_get_int(env, argv[2], &flags) ||
        !enif_get_int(env, argv[3], &follow)) {
        if (dirfd_owned) close(dirfd);
        return enif_make_badarg(env);
    }
    if (rel.size >= MAX_PATH_LEN) {
        if (dirfd_owned) close(dirfd);
        return mk_errno(env, ENAMETOOLONG);
    }
    if (has_nul(&rel)) {
        if (dirfd_owned) close(dirfd);
        return mk_errno(env, EINVAL);
    }
    char path[MAX_PATH_LEN];
    memcpy(path, rel.data, rel.size);
    path[rel.size] = '\0';

    int fd = -1;
    int err = walk_open(dirfd, path, flags, 0644, follow, &fd);
    if (dirfd_owned) close(dirfd);
    if (err != 0) return mk_errno(env, err);

    struct stat st;
    int is_dir = (fstat(fd, &st) == 0) && S_ISDIR(st.st_mode);

    file_handle *h = new_handle(fd, is_dir);
    if (!h) { close(fd); return mk_errno(env, ENOMEM); }
    ERL_NIF_TERM term = enif_make_resource(env, h);
    enif_release_resource(h);
    return mk_ok(env, term);
}

/* open_dir(Path) -- a preopen root, opened once.
 *
 * Separate from open_at because the walk deliberately has no answer for a path
 * that names no component: "." is skipped and an empty walk is an error, which
 * is right for a guest path and wrong for the root the walk starts from. This
 * is the only place a path is resolved by name rather than component by
 * component, and it happens once per preopen rather than once per open. */
static ERL_NIF_TERM open_dir_nif(ErlNifEnv *env, int argc,
                                 const ERL_NIF_TERM argv[]) {
    char root[MAX_PATH_LEN];
    (void)argc;
    if (enif_get_string(env, argv[0], root, sizeof(root), ERL_NIF_LATIN1) <= 0)
        return enif_make_badarg(env);
    int fd = open(root, O_RDONLY | O_DIRECTORY);
    if (fd < 0) return mk_errno(env, errno);
    file_handle *h = new_handle(fd, 1);
    if (!h) { close(fd); return mk_errno(env, ENOMEM); }
    ERL_NIF_TERM term = enif_make_resource(env, h);
    enif_release_resource(h);
    return mk_ok(env, term);
}

/* `enif_realloc_binary' can fail, and a test cannot make it fail. A build
 * with `-DWASM_NIF_FAULTS' has `fail_next_shrink/0', which makes the next
 * shrink fail; no other build has the function or the flag. */
#ifdef WASM_NIF_FAULTS
static int fail_shrink;

static ERL_NIF_TERM fail_next_shrink_nif(ErlNifEnv *env, int argc,
                                         const ERL_NIF_TERM argv[]) {
    (void)argc; (void)argv;
    __atomic_store_n(&fail_shrink, 1, __ATOMIC_SEQ_CST);
    return enif_make_atom(env, "ok");
}

static int shrink_binary(ErlNifBinary *bin, size_t n) {
    if (__atomic_exchange_n(&fail_shrink, 0, __ATOMIC_SEQ_CST)) return 0;
    return enif_realloc_binary(bin, n);
}
#else
static int shrink_binary(ErlNifBinary *bin, size_t n) {
    return enif_realloc_binary(bin, n);
}
#endif

static ERL_NIF_TERM pread_nif(ErlNifEnv *env, int argc,
                              const ERL_NIF_TERM argv[]) {
    file_handle *h;
    ErlNifSInt64 off;
    unsigned long len;
    (void)argc;
    if (!enif_get_resource(env, argv[0], FILE_RES, (void **)&h) ||
        !enif_get_int64(env, argv[1], &off) ||
        !enif_get_ulong(env, argv[2], &len))
        return enif_make_badarg(env);
    if (len > MAX_IO_CHUNK) len = MAX_IO_CHUNK;

    ErlNifBinary bin;
    if (!enif_alloc_binary(len, &bin)) return mk_errno(env, ENOMEM);
    int lerr = handle_lock(h);
    if (lerr != 0) { enif_release_binary(&bin); return mk_errno(env, lerr); }
    ssize_t n = pread(h->fd, bin.data, len, (off_t)off);
    int perr = (n < 0) ? errno : 0;
    enif_mutex_unlock(h->lock);
    if (n < 0) { enif_release_binary(&bin); return mk_errno(env, perr); }
    if (n == 0) { enif_release_binary(&bin); return enif_make_atom(env, "eof"); }
    /* A shrink that fails leaves the binary its full length, with bytes past
     * `n' that no read wrote: refused rather than handed to the guest. */
    if ((unsigned long)n < len && !shrink_binary(&bin, (size_t)n)) {
        enif_release_binary(&bin);
        return mk_errno(env, ENOMEM);
    }
    return mk_ok(env, enif_make_binary(env, &bin));
}

static ERL_NIF_TERM pwrite_nif(ErlNifEnv *env, int argc,
                               const ERL_NIF_TERM argv[]) {
    file_handle *h;
    ErlNifSInt64 off;
    ErlNifBinary data;
    (void)argc;
    if (!enif_get_resource(env, argv[0], FILE_RES, (void **)&h) ||
        !enif_get_int64(env, argv[1], &off) ||
        !enif_inspect_binary(env, argv[2], &data))
        return enif_make_badarg(env);
    size_t len = data.size > MAX_IO_CHUNK ? MAX_IO_CHUNK : data.size;
    int lerr = handle_lock(h);
    if (lerr != 0) return mk_errno(env, lerr);
    ssize_t n = pwrite(h->fd, data.data, len, (off_t)off);
    int perr = (n < 0) ? errno : 0;
    enif_mutex_unlock(h->lock);
    if (n < 0) return mk_errno(env, perr);
    return mk_ok(env, enif_make_ulong(env, (unsigned long)n));
}

/* Write at the end of the file and answer where: {ok, Written, Offset}. The
 * size and the write are one step under the handle's lock, so two appends
 * through one handle never land at the same offset, and an append is one call
 * here rather than a size and then a write. O_APPEND is not used: the same
 * descriptor also reads and writes at positions. At most MAX_IO_CHUNK bytes,
 * as `pwrite_nif' writes; the caller is told the count. */
static ERL_NIF_TERM pwrite_append_nif(ErlNifEnv *env, int argc,
                                      const ERL_NIF_TERM argv[]) {
    file_handle *h;
    ErlNifBinary data;
    (void)argc;
    if (!enif_get_resource(env, argv[0], FILE_RES, (void **)&h) ||
        !enif_inspect_binary(env, argv[1], &data))
        return enif_make_badarg(env);
    size_t len = data.size > MAX_IO_CHUNK ? MAX_IO_CHUNK : data.size;
    int lerr = handle_lock(h);
    if (lerr != 0) return mk_errno(env, lerr);
    struct stat st;
    if (fstat(h->fd, &st) < 0) {
        int serr = errno;
        enif_mutex_unlock(h->lock);
        return mk_errno(env, serr);
    }
    off_t at = st.st_size;
    ssize_t n = pwrite(h->fd, data.data, len, at);
    int perr = (n < 0) ? errno : 0;
    enif_mutex_unlock(h->lock);
    if (n < 0) return mk_errno(env, perr);
    return enif_make_tuple3(env, enif_make_atom(env, "ok"),
                            enif_make_ulong(env, (unsigned long)n),
                            enif_make_int64(env, (ErlNifSInt64)at));
}

/* futimens(Handle, AtimeSpec, MtimeSpec): four 64-bit little-endian words, the
 * same shape OP_SETTIMES takes. An open descriptor has no name to walk, so
 * `fd_filestat_set_times' cannot go through the path ops. */
static ERL_NIF_TERM futimes_nif(ErlNifEnv *env, int argc,
                                const ERL_NIF_TERM argv[]) {
    file_handle *h;
    ErlNifBinary arg;
    struct timespec ts[2];
    (void)argc;
    if (!enif_get_resource(env, argv[0], FILE_RES, (void **)&h) ||
        !enif_inspect_binary(env, argv[1], &arg))
        return enif_make_badarg(env);
    if (!decode_times(&arg, ts)) return enif_make_badarg(env);
    int lerr = handle_lock(h);
    if (lerr != 0) return mk_errno(env, lerr);
    int rc = futimens(h->fd, ts);
    int serr = (rc < 0) ? errno : 0;
    enif_mutex_unlock(h->lock);
    if (rc < 0) return mk_errno(env, serr);
    return enif_make_atom(env, "ok");
}

static ERL_NIF_TERM fstat_nif(ErlNifEnv *env, int argc,
                              const ERL_NIF_TERM argv[]) {
    file_handle *h;
    struct stat st;
    (void)argc;
    if (!enif_get_resource(env, argv[0], FILE_RES, (void **)&h))
        return enif_make_badarg(env);
    int lerr = handle_lock(h);
    if (lerr != 0) return mk_errno(env, lerr);
    int rc = fstat(h->fd, &st);
    int serr = (rc < 0) ? errno : 0;
    enif_mutex_unlock(h->lock);
    if (rc < 0) return mk_errno(env, serr);
    /* The same map `stat_map' builds for a name. It was a second copy of that
     * code and the two drifted the moment fields were added to one of them. */
    return mk_ok(env, stat_map(env, &st));
}

/* An entry's type as `stat_map' names it, without following a symlink: the
 * type the directory records for it, or, where it records none, an lstat of
 * the name relative to the directory being read (`dfd', the listing's own
 * descriptor, never the handle's). An entry gone before it could be stated is
 * `other', as a failed stat of it is. */
static const char *type_of_entry(int dfd, const struct dirent *de) {
#ifdef DT_UNKNOWN
    switch (de->d_type) {
    case DT_DIR: return "directory";
    case DT_REG: return "regular";
    case DT_LNK: return "symlink";
    case DT_UNKNOWN: break;
    default: return "other";
    }
#endif
    struct stat st;
    if (fstatat(dfd, de->d_name, &st, AT_SYMLINK_NOFOLLOW) != 0)
        return "other";
    return type_of_mode(st.st_mode);
}

/* The handle's directory stream, opened on the first listing and kept: under
 * `h->lock', 0 or an errno. `fdopendir' takes ownership of the descriptor it
 * is given, so it gets a duplicate; the handle's own `fd' stays usable for
 * stat and close. */
static int dir_stream(file_handle *h) {
    if (h->dirp != NULL) return 0;
    int dup_fd = dup(h->fd);
    if (dup_fd < 0) return errno;
    h->dirp = fdopendir(dup_fd);
    if (h->dirp == NULL) { int e = errno; close(dup_fd); return e; }
    return 0;
}

/* At most this many entries in one `readdir_batch'. */
#define MAX_BATCH 1024

/* readdir_batch(H, Cookie, Max, Typed) -> {ok, Entries, Next | eof}
 *
 * At most `Max' entries of the handle's directory from `Cookie' (0 to start),
 * read from the stream the handle keeps and under its lock, so a listing and
 * an `fd_readdir' on the same handle each seek to their own place. Names alone,
 * `.' and `..' included, or with `Typed' {Name, Type}, without them, the type
 * as `stat' without following a symlink gives it: what the directory records
 * for the entry, or an lstat where it records none.
 *
 * A whole directory read in one call held a dirty I/O scheduler for as long as
 * the directory took and built every entry at once; `readdir_names/1' and
 * `readdir_types/1' in `wasi_file_nif' now ask batch by batch. `Next' is one
 * past a `telldir' offset, so it is never 0: the first `telldir' on a stream
 * answers 0 on some systems, and 0 would start the listing over. A read error
 * is answered as that error rather than as a short batch. */
static ERL_NIF_TERM readdir_batch_nif(ErlNifEnv *env, int argc,
                                      const ERL_NIF_TERM argv[]) {
    file_handle *h;
    ErlNifUInt64 cookie;
    unsigned max;
    int typed;
    (void)argc;
    if (!enif_get_resource(env, argv[0], FILE_RES, (void **)&h) ||
        !enif_get_uint64(env, argv[1], &cookie) ||
        !enif_get_uint(env, argv[2], &max) || max == 0 || max > MAX_BATCH ||
        !enif_get_int(env, argv[3], &typed))
        return enif_make_badarg(env);
    int lerr = handle_lock(h);
    if (lerr != 0) return mk_errno(env, lerr);
    if (!h->is_dir) {
        enif_mutex_unlock(h->lock);
        return mk_errno(env, ENOTDIR);
    }
    int e = dir_stream(h);
    if (e != 0) { enif_mutex_unlock(h->lock); return mk_errno(env, e); }
    if (cookie == 0)
        rewinddir(h->dirp);
    else if (cookie != h->batch_at)
        seekdir(h->dirp, (long)(cookie - 1));
    h->batch_at = 0;
    int dfd = dirfd(h->dirp);

    ERL_NIF_TERM list = enif_make_list(env, 0);
    unsigned n = 0;
    int end = 0;
    while (n < max) {
        errno = 0;
        struct dirent *de = readdir(h->dirp);
        if (de == NULL) { e = errno; end = 1; break; }
        const char *d = de->d_name;
        int dots = d[0] == '.'
                   && (d[1] == '\0' || (d[1] == '.' && d[2] == '\0'));
        if (typed && dots) continue;
        size_t nlen = strlen(d);
        ERL_NIF_TERM nb;
        unsigned char *p = enif_make_new_binary(env, nlen, &nb);
        memcpy(p, d, nlen);
        ERL_NIF_TERM entry = typed
            ? enif_make_tuple2(env, nb,
                               enif_make_atom(env, type_of_entry(dfd, de)))
            : nb;
        list = enif_make_list_cell(env, entry, list);
        n++;
    }
    if (e != 0) { enif_mutex_unlock(h->lock); return mk_errno(env, e); }
    ERL_NIF_TERM next;
    if (end) {
        next = enif_make_atom(env, "eof");
    } else {
        h->batch_at = (uint64_t)telldir(h->dirp) + 1;
        next = enif_make_uint64(env, h->batch_at);
    }
    enif_mutex_unlock(h->lock);
    return enif_make_tuple3(env, enif_make_atom(env, "ok"), list, next);
}

static int wt_of_mode(mode_t m) {
    if (S_ISDIR(m)) return WT_DIR;
    if (S_ISREG(m)) return WT_REG;
    if (S_ISLNK(m)) return WT_SYMLINK;
    if (S_ISCHR(m)) return WT_CHAR;
    if (S_ISBLK(m)) return WT_BLOCK;
    if (S_ISSOCK(m)) return WT_SOCK_STREAM;
    return WT_UNKNOWN;
}

static void put_u64(unsigned char *p, uint64_t v) {
    for (int i = 0; i < 8; i++) p[i] = (unsigned char)(v >> (8 * i));
}
static void put_u32(unsigned char *p, uint32_t v) {
    for (int i = 0; i < 4; i++) p[i] = (unsigned char)(v >> (8 * i));
}

/* One bounded batch of `fd_readdir' entries, in the WASI wire format the guest
 * reads directly. Fills at most `buflen' bytes (the guest's buffer, already
 * capped by the work ceiling in Erlang), plus the single straddling entry WASI
 * needs so a guest with a too-small buffer can tell it must grow. Cookie 0
 * starts the listing; any other value is a `d_next' this stream emitted (a
 * `telldir' offset) and is sought to on the same handle, which is what the WASI
 * contract and the conformance suite require. Seeking within a guest's own
 * directory is not a boundary crossing, so an unrecognised cookie is left to
 * `seekdir' rather than refused. */
static ERL_NIF_TERM readdir_nif(ErlNifEnv *env, int argc,
                                const ERL_NIF_TERM argv[]) {
    file_handle *h;
    ErlNifUInt64 cookie;
    unsigned int buflen;
    (void)argc;
    if (!enif_get_resource(env, argv[0], FILE_RES, (void **)&h) ||
        !enif_get_uint64(env, argv[1], &cookie) ||
        !enif_get_uint(env, argv[2], &buflen))
        return enif_make_badarg(env);

    int lerr = handle_lock(h);
    if (lerr != 0) return mk_errno(env, lerr);
    if (!h->is_dir) { enif_mutex_unlock(h->lock); return mk_errno(env, ENOTDIR); }

    /* Open the stream once and keep it on the handle. */
    int serr = dir_stream(h);
    if (serr != 0) { enif_mutex_unlock(h->lock); return mk_errno(env, serr); }
    h->batch_at = 0;

    if (cookie == 0)
        rewinddir(h->dirp);
    else
        seekdir(h->dirp, (long)cookie);

    unsigned char *out = enif_alloc(buflen ? buflen : 1);
    if (out == NULL) { enif_mutex_unlock(h->lock);
                       return mk_errno(env, ENOMEM); }
    size_t used = 0;
    int dirfd_for_stat = dirfd(h->dirp);
    int err = 0;

    for (;;) {
        errno = 0;
        struct dirent *de = readdir(h->dirp);
        if (de == NULL) { err = errno; break; }   /* end, or a read error */
        size_t nlen = strlen(de->d_name);
        size_t esz = DIRENT_HDR + nlen;

        /* `d_next': the cookie of the entry after this one, so a guest resumes
         * exactly past it. */
        uint64_t d_next = (uint64_t)telldir(h->dirp);

        int type = WT_UNKNOWN;
        uint64_t ino = 0;
#ifdef _DIRENT_HAVE_D_TYPE
        switch (de->d_type) {
        case DT_DIR: type = WT_DIR; break;
        case DT_REG: type = WT_REG; break;
        case DT_LNK: type = WT_SYMLINK; break;
        case DT_CHR: type = WT_CHAR; break;
        case DT_BLK: type = WT_BLOCK; break;
        case DT_SOCK: type = WT_SOCK_STREAM; break;
        default: type = WT_UNKNOWN; break;
        }
#endif
        if (type == WT_UNKNOWN) {
            struct stat st;
            if (fstatat(dirfd_for_stat, de->d_name, &st,
                        AT_SYMLINK_NOFOLLOW) == 0) {
                type = wt_of_mode(st.st_mode);
                ino = (uint64_t)st.st_ino;
            }
        }
        if (ino == 0) ino = (uint64_t)de->d_ino;

        /* Would this entry overflow the guest buffer? Emit it truncated so the
         * guest learns to grow its buffer, then stop. */
        if (used + esz > buflen) {
            if (used < buflen) {
                unsigned char hdr[DIRENT_HDR];
                put_u64(hdr, d_next);
                put_u64(hdr + 8, ino);
                put_u32(hdr + 16, (uint32_t)nlen);
                hdr[20] = (unsigned char)type;
                hdr[21] = hdr[22] = hdr[23] = 0;
                size_t room = buflen - used;
                size_t take = room < DIRENT_HDR ? room : DIRENT_HDR;
                memcpy(out + used, hdr, take);
                used += take;
                if (take == DIRENT_HDR) {
                    size_t nroom = buflen - used;
                    size_t ntake = nroom < nlen ? nroom : nlen;
                    memcpy(out + used, de->d_name, ntake);
                    used += ntake;
                }
            }
            break;
        }

        unsigned char *p = out + used;
        put_u64(p, d_next);
        put_u64(p + 8, ino);
        put_u32(p + 16, (uint32_t)nlen);
        p[20] = (unsigned char)type;
        p[21] = p[22] = p[23] = 0;
        memcpy(p + DIRENT_HDR, de->d_name, nlen);
        used += esz;
    }

    if (err != 0 && used == 0) {
        enif_free(out);
        enif_mutex_unlock(h->lock);
        return mk_errno(env, err);
    }
    ERL_NIF_TERM bin;
    unsigned char *bp = enif_make_new_binary(env, used, &bin);
    memcpy(bp, out, used);
    enif_free(out);
    enif_mutex_unlock(h->lock);
    return mk_ok(env, bin);
}

static ERL_NIF_TERM ftruncate_nif(ErlNifEnv *env, int argc,
                                  const ERL_NIF_TERM argv[]) {
    file_handle *h;
    ErlNifSInt64 len;
    (void)argc;
    if (!enif_get_resource(env, argv[0], FILE_RES, (void **)&h) ||
        !enif_get_int64(env, argv[1], &len) || len < 0)
        return enif_make_badarg(env);
    int lerr = handle_lock(h);
    if (lerr != 0) return mk_errno(env, lerr);
    int rc = ftruncate(h->fd, (off_t)len);
    int terr = (rc < 0) ? errno : 0;
    enif_mutex_unlock(h->lock);
    if (rc < 0) return mk_errno(env, terr);
    return enif_make_atom(env, "ok");
}

/* What a sync is asked to make durable. The numbers cross from Erlang, so
 * `wasi_fs' names the same three. */
#define SYNC_PLAIN 0    /* fsync(2) as it is: what a stream flush asks for */
#define SYNC_DATA  1    /* the data, as `fd_datasync' and `sync-data' ask */
#define SYNC_ALL   2    /* data and metadata, as `fd_sync' and `sync' ask */

/* One sync, answering 0 or an errno.
 *
 * On macOS fsync(2) hands the data to the drive and stops there: the drive
 * may keep it in its cache and lose it when the power goes. F_FULLFSYNC asks
 * the drive to flush that cache too. It is what Rust's `sync_all', Go's
 * `File.Sync' and so wasmtime give a guest's fsync, and a guest that asks for
 * durability gets it here too. Not every descriptor or filesystem can do a
 * full flush (a pipe answers EBADF, a device ENODEV, an SMB mount ENOTSUP),
 * and fsync is then the most the system offers, which is what SQLite and Go
 * fall back to. Any other failure, an I/O error above all, is reported as
 * itself: a second sync after a failed one can succeed and hide it.
 *
 * Elsewhere the data-only sync is fdatasync(2), where the system has it. */
static int do_sync(int fd, int kind) {
    int rc;
#if defined(__APPLE__) && defined(F_FULLFSYNC)
    if (kind != SYNC_PLAIN) {
        do { rc = fcntl(fd, F_FULLFSYNC); } while (rc < 0 && errno == EINTR);
        if (rc == 0) return 0;
        int e = errno;
        if (e != ENOTSUP && e != ENODEV && e != ENOTTY && e != EINVAL
            && e != EBADF
#if defined(EOPNOTSUPP) && EOPNOTSUPP != ENOTSUP
            && e != EOPNOTSUPP
#endif
            )
            return e;
    }
#elif defined(__linux__) || \
      (defined(_POSIX_SYNCHRONIZED_IO) && _POSIX_SYNCHRONIZED_IO > 0)
    if (kind == SYNC_DATA) {
        do { rc = fdatasync(fd); } while (rc < 0 && errno == EINTR);
        return rc == 0 ? 0 : errno;
    }
#else
    (void)kind;
#endif
    do { rc = fsync(fd); } while (rc < 0 && errno == EINTR);
    return rc == 0 ? 0 : errno;
}

/* Whether a failed sync is reported.
 *
 * A pipe, a socket or a device cannot be synced and does not need to be:
 * there is no disk behind it, EINVAL or ENOTSUP is how the kernel says so,
 * and a guest's defensive fsync on one must not fail. On a regular file or a
 * directory the same two errors mean the filesystem cannot make the data
 * durable. Answering `ok' there tells a database its commit is safe when it
 * is not, so it is reported. Asked under the handle's lock, so `fd' is still
 * the descriptor that failed. */
static int sync_error_matters(int fd, int err) {
    if (err != EINVAL && err != ENOTSUP
#if defined(EOPNOTSUPP) && EOPNOTSUPP != ENOTSUP
        && err != EOPNOTSUPP
#endif
        )
        return 1;
    struct stat st;
    if (fstat(fd, &st) != 0) return 1;
    return S_ISREG(st.st_mode) || S_ISDIR(st.st_mode);
}

/* fsync(Handle, Kind), for a file or a directory alike. */
static ERL_NIF_TERM fsync_nif(ErlNifEnv *env, int argc,
                              const ERL_NIF_TERM argv[]) {
    file_handle *h;
    int kind;
    (void)argc;
    if (!enif_get_resource(env, argv[0], FILE_RES, (void **)&h) ||
        !enif_get_int(env, argv[1], &kind) ||
        kind < SYNC_PLAIN || kind > SYNC_ALL)
        return enif_make_badarg(env);
    int lerr = handle_lock(h);
    if (lerr != 0) return mk_errno(env, lerr);
    int serr = do_sync(h->fd, kind);
    if (serr != 0 && !sync_error_matters(h->fd, serr)) serr = 0;
    enif_mutex_unlock(h->lock);
    if (serr != 0) return mk_errno(env, serr);
    return enif_make_atom(env, "ok");
}

/* Reserve [Off, Off + Len) so that a later write there cannot fail for want of
 * space, growing the file when that is past its end. Answers 0 or an errno.
 *
 * posix_fallocate(3) where the system has it. macOS has F_PREALLOCATE, which
 * reserves from the end of the file only, so this reserves what lies past the
 * end and then grows the file over it, the way OTP's `file:allocate/3' does
 * there: a hole already inside the file is not filled on macOS. A system
 * with neither cannot reserve space here, and says so with ENOTSUP. */
static int do_allocate(int fd, off_t off, off_t len) {
#if defined(__APPLE__) && defined(F_PREALLOCATE)
    struct stat st;
    if (fstat(fd, &st) != 0) return errno;
    off_t want = off + len;
    if (want <= st.st_size) return 0;
    fstore_t fs;
    memset(&fs, 0, sizeof(fs));
    fs.fst_flags = F_ALLOCATECONTIG;
    fs.fst_posmode = F_PEOFPOSMODE;
    fs.fst_offset = 0;
    fs.fst_length = want - st.st_size;
    if (fcntl(fd, F_PREALLOCATE, &fs) < 0) {
        fs.fst_flags = F_ALLOCATEALL;
        if (fcntl(fd, F_PREALLOCATE, &fs) < 0) return errno;
    }
    return ftruncate(fd, want) == 0 ? 0 : errno;
#elif defined(__linux__) || \
      (defined(_POSIX_ADVISORY_INFO) && _POSIX_ADVISORY_INFO > 0)
    int rc;
    /* posix_fallocate answers the error rather than setting errno. */
    do { rc = posix_fallocate(fd, off, len); } while (rc == EINTR);
    return rc;
#else
    (void)fd; (void)off; (void)len;
    return ENOTSUP;
#endif
}

/* allocate(Handle, Offset, Len). `wasi_fs' checks first that Len is above zero
 * and that Offset + Len fits a signed 64-bit offset, so a badarg here means a
 * caller skipped it. */
static ERL_NIF_TERM allocate_nif(ErlNifEnv *env, int argc,
                                 const ERL_NIF_TERM argv[]) {
    file_handle *h;
    ErlNifSInt64 off, len;
    (void)argc;
    if (!enif_get_resource(env, argv[0], FILE_RES, (void **)&h) ||
        !enif_get_int64(env, argv[1], &off) ||
        !enif_get_int64(env, argv[2], &len) ||
        off < 0 || len <= 0 || off > INT64_MAX - len)
        return enif_make_badarg(env);
    int lerr = handle_lock(h);
    if (lerr != 0) return mk_errno(env, lerr);
    int aerr = do_allocate(h->fd, (off_t)off, (off_t)len);
    enif_mutex_unlock(h->lock);
    if (aerr != 0) return mk_errno(env, aerr);
    return enif_make_atom(env, "ok");
}

static ERL_NIF_TERM close_nif(ErlNifEnv *env, int argc,
                              const ERL_NIF_TERM argv[]) {
    file_handle *h;
    (void)argc;
    if (!enif_get_resource(env, argv[0], FILE_RES, (void **)&h))
        return enif_make_badarg(env);
    enif_mutex_lock(h->lock);
    if (h->dirp) { closedir(h->dirp); h->dirp = NULL; }
    h->batch_at = 0;
    if (h->fd >= 0) { close(h->fd); h->fd = -1; }
    enif_mutex_unlock(h->lock);
    return enif_make_atom(env, "ok");
}

static int load(ErlNifEnv *env, void **priv, ERL_NIF_TERM info) {
    (void)priv; (void)info;
    FILE_RES = enif_open_resource_type(env, NULL, "wasi_file",
                                       file_dtor, ERL_NIF_RT_CREATE, NULL);
    return FILE_RES == NULL ? -1 : 0;
}

/* Duplicate a file handle into an independent one. The copy has its own
 * descriptor, so closing either does not touch the other: a read stream taken
 * from a descriptor can outlive it and read after it is dropped, without the
 * stream sharing the descriptor's fd. `dup` copies only the descriptor, so both
 * refer to the same open file description; positional reads (pread) are what the
 * stream uses, so the shared file offset does not matter. */
static ERL_NIF_TERM dup_nif(ErlNifEnv *env, int argc,
                            const ERL_NIF_TERM argv[]) {
    file_handle *h;
    (void)argc;
    if (!enif_get_resource(env, argv[0], FILE_RES, (void **)&h))
        return enif_make_badarg(env);
    int e = handle_lock(h);
    if (e != 0) return mk_errno(env, e);
    int fd = dup(h->fd);
    int is_dir = h->is_dir;
    e = (fd < 0) ? errno : 0;
    enif_mutex_unlock(h->lock);
    if (e != 0) return mk_errno(env, e);
    file_handle *nh = new_handle(fd, is_dir);
    if (!nh) { close(fd); return mk_errno(env, ENOMEM); }
    ERL_NIF_TERM term = enif_make_resource(env, nh);
    enif_release_resource(nh);
    return mk_ok(env, term);
}

/* All of these block, which is exactly what dirty I/O schedulers are for. */
static ErlNifFunc funcs[] = {
    {"open_at",  4, open_at_nif, ERL_NIF_DIRTY_JOB_IO_BOUND},
    {"open_dir", 1, open_dir_nif, ERL_NIF_DIRTY_JOB_IO_BOUND},
    {"dup",      1, dup_nif,     ERL_NIF_DIRTY_JOB_IO_BOUND},
    {"pread",    3, pread_nif,   ERL_NIF_DIRTY_JOB_IO_BOUND},
    {"pwrite",   3, pwrite_nif,  ERL_NIF_DIRTY_JOB_IO_BOUND},
    {"fstat",    1, fstat_nif,   ERL_NIF_DIRTY_JOB_IO_BOUND},
    {"futimes",  2, futimes_nif, ERL_NIF_DIRTY_JOB_IO_BOUND},
    {"readdir",  3, readdir_nif, ERL_NIF_DIRTY_JOB_IO_BOUND},
    {"readdir_batch", 4, readdir_batch_nif, ERL_NIF_DIRTY_JOB_IO_BOUND},
    {"pwrite_append", 2, pwrite_append_nif, ERL_NIF_DIRTY_JOB_IO_BOUND},
    {"close",    1, close_nif,   ERL_NIF_DIRTY_JOB_IO_BOUND},
    {"ftruncate", 2, ftruncate_nif, ERL_NIF_DIRTY_JOB_IO_BOUND},
    {"fsync",    2, fsync_nif,   ERL_NIF_DIRTY_JOB_IO_BOUND},
    {"allocate", 3, allocate_nif, ERL_NIF_DIRTY_JOB_IO_BOUND},
    {"path_op",  4, path_op_nif,  ERL_NIF_DIRTY_JOB_IO_BOUND},
    {"path_op2", 5, path_op2_nif, ERL_NIF_DIRTY_JOB_IO_BOUND},
#ifdef WASM_NIF_FAULTS
    {"fail_next_shrink", 0, fail_next_shrink_nif, 0},
#endif
};

ERL_NIF_INIT(wasi_file_nif, funcs, load, NULL, NULL, NULL)
