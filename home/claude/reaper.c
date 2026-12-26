// claude-reaper PROGRAM [ARG...]: runs PROGRAM and adopts what it leaves
// behind. A process whose parent has ended goes to the nearest "subreaper"
// above it, which without this is systemd --user: on 2026-12-26 an agent's
// `kill -9` of a leftover job's parent most likely hit that, and ended the
// whole login session. Now it would end one Claude session.
//
// It doesn't guard against a kill aimed at systemd's own pid, and what is still
// running when PROGRAM ends goes to systemd after all.
//
// The terminal sees no difference: both share a process group, this one stops
// when PROGRAM does, and ends the way it ended. It also follows PROGRAM's
// working directory, because tmux asks the group's leader for the pane's (new
// terminals and ctrl+click start there), and Claude moves into worktrees.
#define _GNU_SOURCE
#include <errno.h>
#include <signal.h>
#include <stdio.h>
#include <string.h>
#include <sys/prctl.h>
#include <sys/resource.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

static pid_t child;

static int child_stopped(int flags) {
  siginfo_t info = {0};
  return waitid(P_PID, child, &info, WSTOPPED | WNOHANG | flags) == 0 && info.si_pid == child;
}

static int end_like(int status) {
  if (!WIFSIGNALED(status)) return WEXITSTATUS(status);
  int sig = WTERMSIG(status);
  struct rlimit none = {0, 0};
  setrlimit(RLIMIT_CORE, &none); // PROGRAM has dumped its own
  signal(sig, SIG_DFL);
  sigset_t only;
  sigemptyset(&only);
  sigaddset(&only, sig);
  raise(sig);
  sigprocmask(SIG_UNBLOCK, &only, NULL);
  return 128 + sig;
}

int main(int argc, char **argv) {
  if (argc < 2) {
    fprintf(stderr, "usage: claude-reaper PROGRAM [ARG...]\n");
    return 2;
  }
  if (prctl(PR_SET_CHILD_SUBREAPER, 1) != 0) perror("claude-reaper: can't adopt orphans");

  // all taken from sigwaitinfo below; an ignored SIGCHLD would lose the statuses
  const int taken[] = {SIGCHLD, SIGHUP,  SIGINT,  SIGQUIT, SIGTERM,
                       SIGUSR1, SIGUSR2, SIGTSTP, SIGTTIN, SIGTTOU};
  sigset_t set, before;
  sigemptyset(&set);
  for (size_t i = 0; i < sizeof taken / sizeof *taken; i++) sigaddset(&set, taken[i]);
  sigprocmask(SIG_BLOCK, &set, &before);
  struct sigaction was, dfl = {.sa_handler = SIG_DFL};
  sigaction(SIGCHLD, &dfl, &was);

  pid_t self = getpid();
  child = fork();
  if (child < 0) {
    perror("claude-reaper: fork");
    return 1;
  }
  if (child == 0) {
    // if this one is killed, PROGRAM must not run on without a terminal
    prctl(PR_SET_PDEATHSIG, SIGTERM);
    if (getppid() != self) _exit(1);
    sigaction(SIGCHLD, &was, NULL);
    sigprocmask(SIG_SETMASK, &before, NULL);
    execvp(argv[1], argv + 1);
    int e = errno;
    fprintf(stderr, "claude-reaper: %s: %s\n", argv[1], strerror(e));
    _exit(e == ENOENT ? 127 : 126);
  }

  char cwd[32];
  snprintf(cwd, sizeof cwd, "/proc/%d/cwd", child);
  const int on_terminal = isatty(STDIN_FILENO) || isatty(STDOUT_FILENO);
  const struct timespec second = {.tv_sec = 1};
  for (;;) {
    siginfo_t info;
    int sig = sigtimedwait(&set, &info, on_terminal ? &second : NULL);
    if (sig < 0) {
      if (errno == EAGAIN) (void)!chdir(cwd); // if it can't, it stays here
      continue;
    }
    if (sig != SIGCHLD) {
      // One sent by a process was meant for PROGRAM. The terminal sends its
      // own to the whole group, so PROGRAM has those already, except when it
      // closes: then only the session's leader hears of it, which is this
      // process if no shell started it. Stopping is up to PROGRAM.
      int from_process = info.si_code <= 0 && sig != SIGTTIN && sig != SIGTTOU;
      if (from_process || (sig == SIGHUP && getsid(0) == self)) kill(child, sig);
      continue;
    }
    int status;
    pid_t pid;
    while ((pid = waitpid(-1, &status, WNOHANG)) > 0)
      if (pid == child) return end_like(status);
    if (child_stopped(WNOWAIT)) {
      // Look again shortly: when `fg` continues the group, this process can
      // wake a moment before PROGRAM does.
      nanosleep(&(struct timespec){.tv_nsec = 20000000}, NULL);
      if (child_stopped(0)) {
        raise(SIGSTOP);
        kill(child, SIGCONT); // if only this one was continued
      }
    }
  }
}
