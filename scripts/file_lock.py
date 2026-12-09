"""Process locks are kept on disk so concurrent callers always lock the same inode."""
from contextlib import contextmanager
import fcntl
import os
from pathlib import Path

@contextmanager
def file_lock(path):
    path = Path(path)
    path.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
    descriptor = os.open(path, os.O_CREAT | os.O_RDWR | os.O_CLOEXEC | os.O_NOFOLLOW, 0o600)
    try:
        try:
            fcntl.flock(descriptor, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise RuntimeError('另一个操作正在运行，请等待完成后重试：' + str(path)) from None
        yield
    finally:
        os.close(descriptor)
