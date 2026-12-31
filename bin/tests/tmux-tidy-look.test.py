#!/usr/bin/env -S python3 -I -B
"""tmux-tidy-look without a tmux server: what each reading means, what the
pass over the processes makes of a read that fails, and the output line.
TMUX_TIDY_LOOK_UNDER_TEST names another copy of the script (a mutated one).
"""
import contextlib
import errno
import fcntl
import importlib.machinery
import importlib.util
import io
import os
import subprocess
import sys
import termios
import time
import unittest
from unittest import mock

sys.dont_write_bytecode = True
HERE = os.path.dirname(os.path.abspath(__file__))
PATH = os.environ.get('TMUX_TIDY_LOOK_UNDER_TEST') or os.path.join(HERE, '..', 'tmux-tidy-look')
loader = importlib.machinery.SourceFileLoader('look', PATH)
look = importlib.util.module_from_spec(importlib.util.spec_from_loader('look', loader))
loader.exec_module(look)

IDLE = dict(pid=100, starttime=5, exe='/usr/bin/bash', pgrp=100, tpgid=100, tty_nr=34816, tty_rdev=34816,
            tty_path='/dev/pts/0', cgroup_pids=[100], cgroup_children=0, icanon=False, pending=0)
SHELL = dict(pid=100, ppid=1, uid=1000, state='S', tty_nr=34816, fds=['/dev/pts/0'])
def proc(**k): return dict(dict(pid=200, ppid=1, uid=1000, state='S', tty_nr=0, fds=[]), **k)


class Judge(unittest.TestCase):
    def test_idle_shell(self):
        self.assertEqual(look.judge(IDLE, [SHELL], 1000, set()), [])

    def test_executable(self):
        self.assertEqual(look.judge(dict(IDLE, exe='/tmp/bash'), [SHELL], 1000, set()), ['5.exe'])
        self.assertEqual(look.judge(dict(IDLE, exe='/usr/bin/bash (deleted)'), [SHELL], 1000, set()), [])
        self.assertEqual(look.judge(dict(IDLE, exe='/usr/bin/bash (deleted) (deleted)'), [SHELL], 1000, set()), ['5.exe'])

    def test_process_group_in_front(self):
        self.assertEqual(look.judge(dict(IDLE, tpgid=200), [SHELL], 1000, set()), ['5.pgrp'])

    def test_another_controlling_terminal(self):
        self.assertEqual(look.judge(dict(IDLE, tty_nr=34817), [SHELL], 1000, set()), ['5.pgrp'])

    def test_process_unread(self):
        self.assertEqual(look.judge(dict(IDLE, exe=None), [SHELL], 1000, set()), ['5.unread'])
        for fact in ('starttime', 'pgrp', 'tpgid', 'tty_nr'):
            with self.subTest(fact):
                self.assertEqual(look.judge(dict(IDLE, **{fact: None}), [SHELL], 1000, set()), ['5.unread'])

    def test_group_members(self):
        self.assertEqual(look.judge(dict(IDLE, cgroup_pids=[100, 200]), [SHELL], 1000, set()), ['8.group'])
        self.assertEqual(look.judge(dict(IDLE, cgroup_pids=[]), [SHELL], 1000, set()), ['8.group'])

    def test_group_below(self):
        self.assertEqual(look.judge(dict(IDLE, cgroup_children=1), [SHELL], 1000, set()), ['8.group'])

    def test_child(self):
        self.assertEqual(look.judge(IDLE, [SHELL, proc(ppid=100)], 1000, set()), ['8.child'])

    def test_controlling_terminal(self):
        self.assertEqual(look.judge(IDLE, [SHELL, proc(tty_nr=34816)], 1000, set()), ['8.tty'])
        self.assertEqual(look.judge(IDLE, [SHELL, proc(uid=0, tty_nr=34816)], 1000, set()), ['8.tty'])

    def test_terminal_open_by_its_path(self):
        self.assertEqual(look.judge(IDLE, [SHELL, proc(fds=['/dev/pts/0'])], 1000, set()), ['8.open'])
        # The link of a terminal that is gone: this number is another one now.
        self.assertEqual(look.judge(IDLE, [SHELL, proc(fds=['/dev/pts/0 (deleted)', '/dev/pts/01'])], 1000, set()), [])

    def test_terminal_open_through_dev_tty(self):
        self.assertEqual(look.judge(IDLE, [SHELL, proc(tty_nr=34816, fds=['/dev/tty'])], 1000, set()), ['8.tty', '8.open'])
        self.assertEqual(look.judge(IDLE, [SHELL, proc(tty_nr=34817, fds=['/dev/tty'])], 1000, set()), [])

    def test_dev_tty_of_nobody_knows_which_terminal(self):
        self.assertEqual(look.judge(IDLE, [SHELL, proc(tty_nr=0, fds=['/dev/tty'])], 1000, set()), ['8.orphan'])

    def test_files_that_are_not_counted(self):
        self.assertEqual(look.judge(IDLE, [SHELL, proc(fds=None)], 1000, set()), [])            # hides its files: the accepted exception
        self.assertEqual(look.judge(IDLE, [SHELL, proc(fds=None, state='Z')], 1000, set()), []) # exited, holds nothing
        self.assertEqual(look.judge(IDLE, [SHELL, proc(fds=['/dev/pts/0'])], 1000, {200}), [])  # the script's own
        self.assertEqual(look.judge(IDLE, [SHELL, proc(uid=0, fds=None)], 1000, set()), [])     # another user's files are not read
        self.assertEqual(look.judge(IDLE, [dict(SHELL, fds=['/dev/pts/0', '/dev/tty'])], 1000, set()), [])

    def test_only_the_files_of_the_scripts_own_are_passed_over(self):
        own = proc(ppid=100, tty_nr=34816, fds=['/dev/pts/0'])
        self.assertEqual(look.judge(IDLE, [SHELL, own], 1000, {200}), ['8.child', '8.tty'])
        self.assertEqual(look.judge(IDLE, [SHELL, proc(fds=['/dev/tty'])], 1000, {200}), [])

    def test_a_process_that_hides_its_files_is_still_a_child_with_a_terminal(self):
        self.assertEqual(look.judge(IDLE, [SHELL, proc(ppid=100, tty_nr=34816, fds=None)], 1000, set()), ['8.child', '8.tty'])

    def test_surroundings_unread(self):
        self.assertEqual(look.judge(dict(IDLE, cgroup_pids=None), [SHELL], 1000, set()), ['8.unread'])
        self.assertEqual(look.judge(dict(IDLE, cgroup_children=None), [SHELL], 1000, set()), ['8.unread'])
        self.assertEqual(look.judge(IDLE, None, 1000, set()), ['8.unread'])                     # the pass failed

    def test_mode(self):
        self.assertEqual(look.judge(dict(IDLE, icanon=True), [SHELL], 1000, set()), ['9.mode'])

    def test_unread_input(self):
        self.assertEqual(look.judge(dict(IDLE, pending=3), [SHELL], 1000, set()), ['9.input'])

    def test_terminal_unread(self):
        self.assertEqual(look.judge(dict(IDLE, icanon=None), [SHELL], 1000, set()), ['9.unread'])
        self.assertEqual(look.judge(dict(IDLE, pending=None), [SHELL], 1000, set()), ['9.unread'])
        # No device behind the pane's path: no rule can compare with it.
        self.assertEqual(look.judge(dict(IDLE, tty_rdev=None), [SHELL], 1000, set()), ['5.unread', '8.unread', '9.unread'])

    def test_every_reason_once_and_in_order(self):
        busy = dict(IDLE, exe='/usr/bin/vi', tpgid=200, cgroup_pids=[100, 200, 300], cgroup_children=2, icanon=True, pending=3)
        kid = proc(ppid=100, tty_nr=34816, fds=['/dev/pts/0', '/dev/tty'])
        lost = proc(pid=400, fds=['/dev/tty'])
        self.assertEqual(look.judge(busy, [SHELL, kid, dict(kid, pid=300), lost], 1000, set()),
                         ['5.exe', '5.pgrp', '8.group', '8.child', '8.tty', '8.open', '8.orphan', '9.mode', '9.input'])
        self.assertEqual(look.judge(dict.fromkeys(IDLE), [SHELL, lost], 1000, set()),
                         ['5.unread', '8.orphan', '8.unread', '9.unread'])


class Texts(unittest.TestCase):
    def test_stat_of_a_name_with_spaces_and_parentheses(self):
        self.assertEqual(look.parse_stat('7 (a) b (c) S 1 7 7 34816 7 0 0 0 0 0 0 0 0 0 20 0 1 0 99 0')['comm'], 'a) b (c')
        self.assertEqual(look.parse_stat('7 (a) b (c) S 1 7 7 34816 7 0 0 0 0 0 0 0 0 0 20 0 1 0 99 0')['starttime'], 99)
        self.assertEqual(look.parse_stat('7 (a) b (c) S 1 8 9 34816 6 4194304 0 0 0 0 0 0 0 0 20 0 1 0 99 0'),
                         dict(pid=7, comm='a) b (c', state='S', ppid=1, pgrp=8, session=9, tty_nr=34816, tpgid=6, flags=4194304, starttime=99))

    def test_shells(self):
        self.assertTrue(look.is_shell('/bin/dash')); self.assertFalse(look.is_shell('/usr/local/bin/bash'))
        for name in ('bash', 'zsh', 'sh', 'fish', 'dash'):
            self.assertTrue(look.is_shell('/usr/bin/' + name), name)
        for exe in ('bash', '/usr/bin/bash5', '/usr/bin/ssh', '/usr/bin/x/bash', '/usr/bin/', '/sbin/sh', ''):
            self.assertFalse(look.is_shell(exe), exe)

    def test_output_line_is_one_word_a_field(self):
        def line(**k): return look.line_for('@4', dict(IDLE, **k), ['5.exe', '9.mode'])
        self.assertEqual(look.line_for('@4', IDLE, []), '@4 5 /usr/bin/bash')
        self.assertEqual(line(), '@4 5 /usr/bin/bash 5.exe 9.mode')
        self.assertEqual(line(exe='/usr/bin/bash (deleted)'), '@4 5 /usr/bin/bash 5.exe 9.mode')
        self.assertEqual(line(exe='/opt/my shell/bash'), '@4 5 - 5.exe 9.mode')
        self.assertEqual(line(exe='/usr/bin/bash (deleted) (deleted)'), '@4 5 - 5.exe 9.mode')
        self.assertEqual(line(exe='/tmp/a\nb'), '@4 5 - 5.exe 9.mode')
        # White space at the end is white space too: a line break there would
        # put the reasons on a line of their own, which the reader loses.
        for end in '\n', ' ', '\t', '\r', '\x0b':
            with self.subTest(end):
                self.assertEqual(line(exe='/tmp/bash' + end), '@4 5 - 5.exe 9.mode')
        self.assertEqual(line(exe=None), '@4 5 - 5.exe 9.mode')
        self.assertEqual(line(starttime=None), '@4 - /usr/bin/bash 5.exe 9.mode')


def failing(call, errors):
    """call, but failing with errors[<the end of the path>] where the path ends that way."""
    def wrapped(path, *rest, **k):
        for end, code in errors.items():
            if str(path).endswith(end):
                raise OSError(code, os.strerror(code), path)
        return call(path, *rest, **k)
    return wrapped


def then(first, later):
    """first for the first call, later for every call after it."""
    calls = iter([first])
    return lambda *given: next(calls, later)(*given)


read_text = look.read_text  # the script's own, also while a test has another in its place


def with_flags(change):
    """read_text for a stat, with the kernel's flags of the process changed."""
    def read(path):
        name, _, fields = read_text(path).rpartition(') ')
        fields = fields.split(' ')
        fields[6] = str(change(int(fields[6])))
        return f'{name}) {" ".join(fields)}'
    return read


class Pass(unittest.TestCase):
    """The pass over a /proc that holds one process: a real one with three
    descriptors, of which chosen reads fail."""

    def setUp(self):
        self.child = subprocess.Popen(['sh', '-c', 'echo; read line'], stdin=subprocess.PIPE,
                                      stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
        self.addCleanup(self.child.communicate)
        self.addCleanup(self.child.kill)
        self.child.stdout.readline()  # it runs; until then it can have a library open
        self.assertEqual(sorted(os.listdir(f'/proc/{self.child.pid}/fd')), ['0', '1', '2'])
        self.links = [f'pipe:[{os.fstat(pipe.fileno()).st_ino}]' for pipe in (self.child.stdin, self.child.stdout)] + ['/dev/null']

    def run_pass(self, uid=None, links={}, listing={}, owner={}, stat={}, again=None):
        """again reads stat in place of every reading of it but the first."""
        listdir = failing(os.listdir, listing)
        first = failing(read_text, stat)
        only = lambda path: [str(self.child.pid), 'self', 'meminfo'] if path == '/proc' else listdir(path)
        with mock.patch.object(os, 'listdir', only), \
                mock.patch.object(os, 'readlink', failing(os.readlink, links)), \
                mock.patch.object(os, 'stat', failing(os.stat, owner)), \
                mock.patch.object(look, 'read_text', then(first, again or first)):
            return look.read_processes(os.getuid() if uid is None else uid)

    def files(self, **k):
        """What the pass says of the process's files; it must be there, and be the test's own child."""
        procs = self.run_pass(**k)
        self.assertEqual([(p['pid'], p['ppid'], p['uid']) for p in procs], [(self.child.pid, os.getpid(), os.getuid())])
        return procs[0]['fds']

    def test_all_read(self):
        self.assertEqual(self.files(), self.links)

    def test_another_users_files_are_not_read(self):
        self.assertIsNone(self.files(uid=os.getuid() + 1))

    def test_every_link_refused_is_hiding_them(self):
        for code in (errno.EACCES, errno.EPERM):
            self.assertIsNone(self.files(links={'/fd/0': code, '/fd/1': code, '/fd/2': code}))

    def test_some_links_refused_fails_the_pass(self):
        for refused in ('0', '01', '12', '2'):
            with self.subTest(refused):
                self.assertIsNone(self.run_pass(links={'/fd/' + n: errno.EACCES for n in refused}))

    def test_some_links_refused_by_a_process_that_is_gone_passes_it_over(self):
        for code in (errno.ENOENT, errno.ESRCH):
            with self.subTest(errno.errorcode[code]):
                self.assertEqual(self.run_pass(links={'/fd/1': errno.EACCES}, again=failing(read_text, {'/stat': code})), [])

    def test_some_links_refused_by_a_process_that_has_ended_leave_those_that_were_read(self):
        def ended(path):
            self.child.stdin.write(b'\n')  # what it waits for; it ends, and stays until it is reaped
            self.child.stdin.flush()
            os.waitid(os.P_PID, self.child.pid, os.WEXITED | os.WNOWAIT)
            return read_text(path)
        self.assertEqual(self.files(links={'/fd/1': errno.EACCES}, again=ended), [self.links[0], self.links[2]])

    def test_some_links_refused_by_a_process_that_is_ending_leave_those_that_were_read(self):
        # Not a zombie yet: only the kernel's exiting flag tells it from one that lives.
        # A link that was read is a fact, a terminal among them: it still counts.
        for code in (errno.EACCES, errno.EPERM):
            with self.subTest(errno.errorcode[code]):
                self.assertEqual(self.files(links={'/fd/1': code}, again=with_flags(lambda flags: flags | 0x4)),
                                 [self.links[0], self.links[2]])
                self.assertIsNone(self.run_pass(links={'/fd/1': code}, again=with_flags(lambda flags: 0xffffffff & ~0x4)))

    def test_some_links_refused_and_no_second_reading_fails_the_pass(self):
        for code in (errno.EACCES, errno.EIO):
            with self.subTest(errno.errorcode[code]):
                self.assertIsNone(self.run_pass(links={'/fd/1': errno.EACCES}, again=failing(read_text, {'/stat': code})))
        self.assertIsNone(self.run_pass(links={'/fd/1': errno.EACCES}, again=lambda path: 'no stat'))

    def test_only_a_mixed_result_is_read_twice(self):
        never = mock.Mock(side_effect=AssertionError('stat was read again'))
        self.assertEqual(self.files(again=never), self.links)
        self.assertIsNone(self.files(links={'/fd/' + n: errno.EACCES for n in '012'}, again=never))
        self.assertIsNone(self.files(listing={'/fd': errno.EACCES}, again=never))
        self.assertIsNone(self.run_pass(links={'/fd/2': errno.EIO}, again=never))

    def test_a_closed_link_is_neither_read_nor_refused(self):
        self.assertIsNone(self.files(links={'/fd/0': errno.ENOENT, '/fd/1': errno.EACCES, '/fd/2': errno.EACCES}))
        self.assertIsNone(self.files(links={'/fd/0': errno.EACCES, '/fd/1': errno.EACCES, '/fd/2': errno.ENOENT}))
        self.assertIsNone(self.run_pass(links={'/fd/0': errno.ENOENT, '/fd/1': errno.EACCES}))
        self.assertEqual(self.files(links={'/fd/1': errno.ENOENT}), [self.links[0], self.links[2]])
        self.assertEqual(self.files(links={'/fd/' + n: errno.ENOENT for n in '012'}), [])

    def test_any_other_error_of_a_link_fails_the_pass(self):
        self.assertIsNone(self.run_pass(links={'/fd/2': errno.EIO}))
        self.assertIsNone(self.run_pass(links={'/fd/' + n: errno.EIO for n in '012'}))

    def test_listing_refused_is_hiding_them(self):
        self.assertIsNone(self.files(listing={'/fd': errno.EACCES}))

    def test_any_other_error_of_the_listing_fails_the_pass(self):
        self.assertIsNone(self.run_pass(listing={'/fd': errno.EMFILE}))

    def test_a_process_that_goes_away_is_passed_over(self):
        for code in (errno.ENOENT, errno.ESRCH):
            for read in (dict(stat={'/stat': code}), dict(owner={str(self.child.pid): code}), dict(listing={'/fd': code})):
                with self.subTest(errno.errorcode[code], **read):
                    self.assertEqual(self.run_pass(**read), [])
        self.assertEqual(self.run_pass(links={'/fd/1': errno.ESRCH}), [])

    def test_a_process_that_cannot_be_read_fails_the_pass(self):
        self.assertIsNone(self.run_pass(stat={'/stat': errno.EACCES}))
        self.assertIsNone(self.run_pass(owner={str(self.child.pid): errno.EACCES}))
        with mock.patch.object(look, 'parse_stat', side_effect=ValueError):
            self.assertIsNone(self.run_pass())


class Terminal(unittest.TestCase):
    def setUp(self):
        self.master, self.slave = os.openpty()
        self.addCleanup(os.close, self.master)
        self.addCleanup(os.close, self.slave)
        self.path = os.ttyname(self.slave)
        self.device = os.fstat(self.slave).st_rdev

    def test_mode_and_unread_input(self):
        self.assertEqual(look.read_device(self.path), self.device)
        self.assertEqual(look.read_terminal(self.path, self.device), (True, 0))
        mode = termios.tcgetattr(self.slave)
        mode[3] &= ~termios.ICANON
        termios.tcsetattr(self.slave, termios.TCSANOW, mode)
        os.write(self.master, b'abc')
        end = time.monotonic() + 5  # what was written reaches the other side a moment later
        while fcntl.ioctl(self.slave, termios.FIONREAD, bytes(4)) != (3).to_bytes(4, sys.byteorder) and time.monotonic() < end:
            time.sleep(0.01)
        self.assertEqual(look.read_terminal(self.path, self.device), (False, 3))

    def test_another_device_behind_the_path(self):
        self.assertEqual(look.read_terminal(self.path, self.device + 1), (None, None))
        self.assertEqual(look.read_terminal(self.path, None), (None, None))

    def test_no_terminal(self):
        self.assertEqual(look.read_terminal('/dev/null', os.stat('/dev/null').st_rdev), (None, None))
        self.assertEqual(look.read_terminal('/dev/pts/999999', self.device), (None, None))
        self.assertIsNone(look.read_device('/dev/pts/999999'))
        self.assertIsNone(look.read_device(PATH))  # a file has no device number, and 0 is "no terminal" in stat


class Run(unittest.TestCase):
    def script(self, text, **env):
        done = subprocess.run([sys.executable, '-I', '-B', PATH], input=text, capture_output=True, env={**os.environ, **env})
        self.assertEqual((done.returncode, done.stderr), (0, b''))
        return done.stdout.splitlines()

    def test_a_bad_line_gives_a_line_that_keeps(self):
        me = b'%d' % os.getpid()
        bad = [b'', b'   ', b'@7', b'@7 ', b'@7 ' + me, b'@7  /dev/pts/0', b'@7 ' + me + b' ', b'@7 x /dev/pts/0',
               b'@7 -1 /dev/pts/0', b'@7 ' + me + b' /dev/tty', b'@7 ' + me + b' /dev/null', b'@7 ' + me + b' /etc/passwd',
               b'@7 ' + me + b' /dev/pts/0 more', b'@7 ' + me + b' /dev//pts/0', b'@7  ' + me + b' /dev/pts/0',
               b' @7 ' + me + b' /dev/pts/0', b'7 ' + me + b' /dev/pts/0', b'@7x ' + me + b' /dev/pts/0', b'\xff\xfe',
               '@٧ 1 /dev/pts/0'.encode()]
        for locale in ('C', 'C.UTF-8'):
            out = self.script(b'\n'.join(bad) + b'\n', LC_ALL=locale)
            self.assertEqual(len(out), len(bad))
            for given, line in zip(bad, out):
                with self.subTest(given, locale=locale):
                    window, start, exe, *reasons = line.split(b' ')
                    self.assertEqual((window, start, exe), (b'@7' if given[:3].strip() == b'@7' and given[:1] == b'@' else b'-', b'-', b'-'))
                    self.assertEqual([r for r in reasons if r != b'8.orphan'], [b'5.unread', b'8.unread', b'9.unread'])

    def test_no_line_gives_no_line(self):
        self.assertEqual(self.script(b''), [])

    def test_a_process_that_is_not_there(self):
        gone = subprocess.Popen(['true'])
        gone.wait()
        window, start, exe, *reasons = self.script(b'@7 %d /dev/pts/999999' % gone.pid)[0].split(b' ')
        self.assertEqual((window, start, exe), (b'@7', b'-', b'-'))
        self.assertEqual([r for r in reasons if r != b'8.orphan'], [b'5.unread', b'8.unread', b'9.unread'])

    def test_no_list_of_processes_is_status_4_and_no_output(self):
        listdir = failing(os.listdir, {'/proc': errno.EACCES})
        out, err = io.TextIOWrapper(io.BytesIO()), io.StringIO()
        with mock.patch.object(os, 'listdir', listdir), mock.patch.object(sys, 'stdin', io.TextIOWrapper(io.BytesIO(b'@7 1 /dev/pts/0\n'))), \
                contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            self.assertEqual(look.main(), 4)
        out.flush()
        self.assertEqual((out.buffer.getvalue(), err.getvalue()), (b'', ''))


if __name__ == '__main__':
    unittest.main()
