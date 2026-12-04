"""Minimal Web Push sender (RFC 8291 aes128gcm payload encryption + RFC 8292 VAPID).
Needs the `cryptography` package (the pyenv Python has it; macOS's /usr/bin/python3 doesn't)."""
import base64, json, os, time, urllib.error, urllib.parse, urllib.request

from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec
from cryptography.hazmat.primitives.asymmetric.utils import decode_dss_signature
from cryptography.hazmat.primitives.ciphers.aead import AESGCM
from cryptography.hazmat.primitives.kdf.hkdf import HKDF

PT = serialization.PublicFormat.UncompressedPoint
ENC = serialization.Encoding.X962


def b64u(b):
    return base64.urlsafe_b64encode(b).rstrip(b"=").decode()


def ub64(s):
    return base64.urlsafe_b64decode(s + "=" * (-len(s) % 4))


def _hkdf(salt, info, ikm, n):
    return HKDF(algorithm=hashes.SHA256(), length=n, salt=salt, info=info).derive(ikm)


def load_vapid(path):
    """Create the VAPID key pair on first use (file is 0600)."""
    if not os.path.exists(path):
        key = ec.generate_private_key(ec.SECP256R1())
        pem = key.private_bytes(serialization.Encoding.PEM, serialization.PrivateFormat.PKCS8,
                                serialization.NoEncryption())
        fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
        os.write(fd, pem)
        os.close(fd)
    key = serialization.load_pem_private_key(open(path, "rb").read(), password=None)
    return key, b64u(key.public_key().public_bytes(ENC, PT))


def encrypt(sub, payload: bytes, salt=None, as_key=None):
    ua_pub = ub64(sub["keys"]["p256dh"])
    auth = ub64(sub["keys"]["auth"])
    as_key = as_key or ec.generate_private_key(ec.SECP256R1())
    as_pub = as_key.public_key().public_bytes(ENC, PT)
    shared = as_key.exchange(ec.ECDH(), ec.EllipticCurvePublicKey.from_encoded_point(ec.SECP256R1(), ua_pub))
    ikm = _hkdf(auth, b"WebPush: info\x00" + ua_pub + as_pub, shared, 32)
    salt = salt or os.urandom(16)
    cek = _hkdf(salt, b"Content-Encoding: aes128gcm\x00", ikm, 16)
    nonce = _hkdf(salt, b"Content-Encoding: nonce\x00", ikm, 12)
    body = AESGCM(cek).encrypt(nonce, payload + b"\x02", None)  # 0x02 = last record delimiter
    return salt + (4096).to_bytes(4, "big") + bytes([len(as_pub)]) + as_pub + body


def vapid_header(key, pub_b64, endpoint, subject):
    u = urllib.parse.urlsplit(endpoint)
    head = b64u(json.dumps({"typ": "JWT", "alg": "ES256"}, separators=(",", ":")).encode())
    claims = b64u(json.dumps({"aud": f"{u.scheme}://{u.netloc}", "exp": int(time.time()) + 12 * 3600,
                              "sub": subject}, separators=(",", ":")).encode())
    r, s = decode_dss_signature(key.sign(f"{head}.{claims}".encode(), ec.ECDSA(hashes.SHA256())))
    sig = b64u(r.to_bytes(32, "big") + s.to_bytes(32, "big"))
    return f"vapid t={head}.{claims}.{sig}, k={pub_b64}"


def send(sub, data: dict, key, pub_b64, subject, ttl=3600, urgency="high"):
    """Returns the push service's HTTP status (201 = accepted; 404/410 = subscription gone)."""
    req = urllib.request.Request(sub["endpoint"], data=encrypt(sub, json.dumps(data).encode()), method="POST",
                                 headers={"Authorization": vapid_header(key, pub_b64, sub["endpoint"], subject),
                                          "Content-Encoding": "aes128gcm", "Content-Type": "application/octet-stream",
                                          "TTL": str(ttl), "Urgency": urgency})
    try:
        return urllib.request.urlopen(req, timeout=15).status
    except urllib.error.HTTPError as e:
        return e.code
    except Exception:
        return 0
