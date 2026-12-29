"""Run from engine/ after building build/desk. Bound output even if the reader repeats an error forever."""
import json
import subprocess
import tempfile

with tempfile.TemporaryFile() as requests:
    # A regular file can deliver the excess byte and newline in the same read.
    requests.write(b'{}' + b' ' * 65534 + b'\n' + b'x' * 65537 + b'\n{}\n' + b'x' * 200000)
    requests.seek(0)
    with subprocess.Popen(['build/desk', 'bench/controlled/hiawatha.epub', 'assets/fonts/Literata'],
                          stdin=requests, stdout=subprocess.PIPE) as reader:
        try:
            output = reader.stdout.read(4096)
            assert len(output) < 4096, 'unbounded reader output'
            assert reader.wait(timeout=5) == 0
        finally:
            if reader.poll() is None:
                reader.kill()
    errors = [json.loads(line)['error'] for line in output.splitlines()]
    assert len(errors) == 4 and 'op' in errors[0] and errors[0] == errors[2], errors
    assert '65536' in errors[1] and errors[1] == errors[3], errors
