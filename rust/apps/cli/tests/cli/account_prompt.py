import base64
import hashlib
import hmac
import json
import os
import pty
import re
import select
import signal
import subprocess
import sys
import termios
import time

binary, origin, email = sys.argv[1:4]


def run(args, replies, expected_exit=0):
    pid, fd = pty.fork()
    if pid == 0:
        os.execv(binary, args)
    output = b""
    deadline = time.monotonic() + 90

    def expect(text):
        nonlocal output
        while text not in output:
            assert time.monotonic() < deadline, output.decode(errors="replace")
            if select.select([fd], [], [], 0.1)[0]:
                output += os.read(fd, 65536)
        before, output = output.split(text, 1)
        return before

    def send(value, secure=False):
        while secure and termios.tcgetattr(fd)[3] & termios.ECHO:
            assert time.monotonic() < deadline, output.decode(errors="replace")
            time.sleep(0.01)
        os.write(fd, value + b"\r")

    try:
        replies(expect, send)
        while time.monotonic() < deadline:
            done, status = os.waitpid(pid, os.WNOHANG)
            if done:
                assert os.waitstatus_to_exitcode(status) == expected_exit, output.decode(errors="replace")
                return
            if select.select([fd], [], [], 0.1)[0]:
                try:
                    output += os.read(fd, 65536)
                except OSError:
                    pass
        raise AssertionError(output.decode(errors="replace"))
    finally:
        os.close(fd)
        try:
            os.kill(pid, signal.SIGKILL)
            os.waitpid(pid, 0)
        except ProcessLookupError:
            pass


def create(expect, send):
    for prompt, answer, secure in [
        (b"Email:", email.encode(), False),
        (b"privacy policy?", b"y", False),
        (b"Email verification code:", b"123456", True),
        (b"Password:", b"disposable-password", True),
        (b"Confirm password:", b"disposable-password", True),
    ]:
        expect(prompt)
        send(answer, secure)
    expect(b"Created ")


def enable(expect, send, expire=False):
    text = expect(b"Authenticator code:")
    secret = re.search(rb"authenticator: ([A-Z2-7]+)", text)[1]
    send(b"invalid", True)
    expect(b"Code not accepted. Check the code and your computer's date and time, then try again.")
    expect(b"Authenticator code:")
    if expire:
        print("expire", flush=True)
        assert sys.stdin.readline().strip() == "expired"
    key = base64.b32decode(secret + b"=" * (-len(secret) % 8))
    digest = hmac.new(key, (int(time.time()) // 30).to_bytes(8, "big"), hashlib.sha1).digest()
    offset = digest[-1] & 15
    code = (int.from_bytes(digest[offset:offset + 4], "big") & 0x7fffffff) % 1000000
    send(f"{code:06d}".encode(), True)
    if expire:
        expect(b"401")


def change_email(expect, send):
    changed = b"changed-" + email.encode()
    expect(b"Email:")
    send(b" " + changed.upper() + b" ")
    expect(b"Verification code sent to " + changed + b".")
    print("code", flush=True)
    code = sys.stdin.readline().strip()
    expect(b"Email verification code:")
    send(f"{(int(code) + 1) % 1000000:06d}".encode(), True)
    expect(b"Incorrect verification code. Try again.")
    expect(b"Email verification code:")
    send(code.encode(), True)
    expect(b"Email changed to " + changed + b".")


def confirm_disable(expect, send, prompt, answer, expected_output):
    expect(prompt)
    send(answer)
    expect(expected_output)


def login(expect, send, email_mfa):
    expect(b"Password:")
    send(b"wrong-password", True)
    if email_mfa:
        expect(b"Email verification code:")
        send(b"123456", True)
    expect(b"Incorrect password. Try again.")
    expect(b"Password:")
    send(b"disposable-password", True)
    expect(b"Logged in")


def passkey(expect, send):
    expect(b"Password:")
    send(" secret 🙂 ".encode(), True)
    expect(b"Email verification code:")
    send(b"123456", True)
    expect(b"Could not open the browser.")
    url = expect(b"Press Enter after completing authentication")
    assert b"clientPackage=io.ente.auth" in url, url
    assert b"passkeySessionID=passkey-session" in url, url
    assert b"redirect=ente-cli%3A%2F%2Fpasskey" in url, url
    send(b"")
    expect(b"Passkey authentication is not complete.")
    expect(b"Press Enter after completing authentication")
    assert not os.path.exists(os.path.join(os.environ["ENTE_CLI_HOME"], "vault.json"))
    send(b"")
    expect(b"Logged in")


def set_up_srp(expect, send):
    expect(f"Disable email verification for {email} on {origin}?".encode())
    send(b"y")
    expect(b"Password:")
    if sys.argv[6:] == ["race"]:
        print("password", flush=True)
        assert sys.stdin.readline().strip() == "raced"
    send(sys.argv[5].encode(), True)
    expect(b"Email verification is disabled.")


if sys.argv[4:] == ["passkey"]:
    run([binary, "account", "login", "--app", "auth", "--host", origin, "--email", email], passkey)
    sys.exit()
if sys.argv[4:5] == ["srp"]:
    run([binary, "account", "email-mfa", "disable"], set_up_srp)
    sys.exit()

run([binary, "account", "create", "--host", origin], create)
for email_mfa in [True, False]:
    subprocess.run(
        [binary, "photos", "api", "/users/email-mfa", "--method", "PUT", "--body", "-"],
        input=json.dumps({"isEnabled": email_mfa}).encode(), check=True, capture_output=True,
    )
    run([binary, "account", "login", "--app", "photos", "--email", email],
        lambda expect, send: login(expect, send, email_mfa))
run([binary, "account", "totp", "enable"],
    lambda expect, send: enable(expect, send, expire=True), expected_exit=1)
run([binary, "account", "totp", "enable"], enable)
run([binary, "account", "change-email"], change_email)

changed = f"changed-{email}"
subprocess.run([binary, "account", "email-mfa", "enable"], check=True, capture_output=True)
email_mfa_prompt = f"Disable email verification for {changed} on {origin}?".encode()
run([binary, "account", "email-mfa", "disable"],
    lambda expect, send: confirm_disable(expect, send, email_mfa_prompt, b"", b"cancelled"),
    expected_exit=1)
assert json.loads(
    subprocess.check_output([binary, "account", "email-mfa", "status", "--json"])
)["emailMfaEnabled"] is True
run([binary, "account", "email-mfa", "disable"],
    lambda expect, send: confirm_disable(
        expect, send, email_mfa_prompt, b"y", b"Email verification is disabled."
    ))
totp_prompt = f"Disable authenticator protection for {changed} on {origin}?".encode()
run([binary, "account", "totp", "disable"],
    lambda expect, send: confirm_disable(expect, send, totp_prompt, b"n", b"cancelled"),
    expected_exit=1)
assert json.loads(
    subprocess.check_output([binary, "account", "totp", "status", "--json"])
)["totpEnabled"] is True
run([binary, "account", "totp", "disable"],
    lambda expect, send: confirm_disable(
        expect, send, totp_prompt, b"y", b"Authenticator protection is disabled."
    ))
