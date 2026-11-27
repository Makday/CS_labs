# Laboratory Work nr. 5: Public Key Infrastructure (PKI) and Digital Signatures

## 1. Objective

Build an internal PKI with OpenSSL. The system must:

- create a root Certificate Authority (CA) with a self-signed certificate;
- issue certificates for users;
- let users sign files and let anyone verify those signatures;
- revoke a user's certificate, after which the signature is no longer trusted.

### Requirements and how they were met

| Requirement | Implementation |
|---|---|
| RSA for private keys | `openssl genrsa` is used for all keys |
| CA private key: 4096 bits | `CA_BITS=4096` |
| CA self-signed certificate: 10 years (3650 days) | `CA_DAYS=3650` |
| User keys: at least 2048 bits | `USER_BITS=2048` |
| User certificate validity: 365 days | `USER_DAYS=365` |
| Issue and revoke certificates | `openssl ca` and `openssl ca -revoke` |
| Sign and verify a file | `openssl dgst -sha256 -sign` / `-verify` |

> **Note on DSA.** The title mentions DSA (Digital Signature Algorithm), but the requirements specify RSA keys. The signatures are therefore **RSA signatures with SHA-256** (RSASSA-PKCS1-v1_5), which is a digital signature scheme just as DSA is.

## 2. Theory in brief

- **Private key**: secret, kept by its owner; used to create signatures.
- **Public key**: shared freely; used to verify signatures.
- **Certificate (X.509)**: a document that binds a public key to an identity (here `CN=alice`). It is signed by the CA.
- **CA**: the trusted party. Its self-signed certificate (`ca.crt`) is the *trust anchor*. Anyone who trusts the CA can trust certificates it signed.
- **CSR (Certificate Signing Request)**: a request created by the user containing their public key and identity, signed with their private key to prove ownership.
- **Digital signature**: the SHA-256 hash of the file, encrypted with the signer's private key. Verification recomputes the hash and compares it with the value recovered using the public key. If the file changes by even one byte, verification fails.
- **CRL (Certificate Revocation List)**: a list, signed by the CA, of serial numbers of certificates that must no longer be trusted before their expiry date.

## 3. Implementation

Everything is automated by one Bash script, `pki.sh`. The commands are `init`, `issue`, `sign`, `verify`, `revoke`, `list`, `demo` and `clean`. `./pki.sh demo` runs the full scenario.

### 3.1 Directory structure

```
pki/
├── ca/
│   ├── openssl.cnf        CA configuration
│   ├── private/ca.key     CA private key (4096-bit RSA, mode 400)
│   ├── ca.crt             CA self-signed certificate
│   ├── index.txt          database of issued certificates (V/R)
│   ├── serial             next serial number
│   ├── crlnumber          next CRL number
│   ├── newcerts/          copy of every issued certificate (<serial>.pem)
│   ├── crl/ca.crl.pem     Certificate Revocation List
│   └── ca_and_crl.pem     CA certificate + CRL (used for revocation checks)
└── users/
    ├── alice/ alice.key  alice.csr  alice.crt  alice.pub
    └── bob/   bob.key    bob.csr    bob.crt    bob.pub
```

### 3.2 Step 1: Initialise the CA (`./pki.sh init`)

The script creates the directories and the files `index.txt` (empty), `serial` (starts at `1000`) and `crlnumber` (starts at `1000`). It then writes `openssl.cnf`, which defines the CA paths, SHA-256 as the default digest, and the certificate extensions:

- `v3_ca` (CA certificate): `CA:TRUE`, key usage `keyCertSign, cRLSign`.
- `user_cert` (user certificates): `CA:FALSE`, key usage `digitalSignature, nonRepudiation`.

**Root private key (4096 bits):**

```bash
openssl genrsa -out pki/ca/private/ca.key 4096
chmod 400 pki/ca/private/ca.key
```

**Self-signed certificate (3650 days):**

```bash
openssl req -config pki/ca/openssl.cnf -x509 -new -sha256 \
    -key pki/ca/private/ca.key -days 3650 -extensions v3_ca \
    -subj "/O=Lab PKI/CN=Lab Root CA" -out pki/ca/ca.crt
```

`-x509` makes `req` output a certificate instead of a CSR, signed with the same key (self-signed).

**Initial CRL.** An empty CRL is generated so that revocation checks work from the start:

```bash
openssl ca -config pki/ca/openssl.cnf -gencrl -out pki/ca/crl/ca.crl.pem
```

### 3.3 Step 2: Issue user certificates (`./pki.sh issue alice`)

**a) User private key (2048 bits):**

```bash
openssl genrsa -out pki/users/alice/alice.key 2048
```

**b) Certificate signing request:**

```bash
openssl req -config pki/ca/openssl.cnf -new -sha256 \
    -key pki/users/alice/alice.key -subj "/O=Lab PKI/CN=alice" \
    -out pki/users/alice/alice.csr
```

**c) The CA signs the CSR (365 days):**

```bash
openssl ca -config pki/ca/openssl.cnf -batch -notext \
    -in pki/users/alice/alice.csr -days 365 -extensions user_cert \
    -out pki/users/alice/alice.crt
```

`openssl ca` also records the certificate in `index.txt`, assigns it the next serial number and stores a copy in `newcerts/`. This database is what makes revocation possible.

### 3.4 Step 3: Sign a file (`./pki.sh sign alice document.txt`)

```bash
openssl dgst -sha256 -sign pki/users/alice/alice.key \
    -out document.txt.sig document.txt
```

This hashes the file with SHA-256 and encrypts the hash with alice's private key. The result is a 256-byte signature, which matches the 2048-bit key size.

### 3.5 Step 4: Verify (`./pki.sh verify alice document.txt`)

Verification has two parts.

**Part 1: is the certificate trustworthy?**

```bash
openssl verify -crl_check -CAfile pki/ca/ca_and_crl.pem pki/users/alice/alice.crt
```

This checks that the certificate was signed by our CA, that it has not expired, and, because of `-crl_check`, that its serial number is not on the CRL.

**Part 2: does the signature match the file?**

```bash
openssl x509 -in pki/users/alice/alice.crt -pubkey -noout > pki/users/alice/alice.pub
openssl dgst -sha256 -verify pki/users/alice/alice.pub \
    -signature document.txt.sig document.txt
```

This extracts the public key from the certificate and verifies the signature. It prints `Verified OK` if it is correct.

### 3.6 Step 5: Revoke a certificate (`./pki.sh revoke alice`)

```bash
openssl ca -config pki/ca/openssl.cnf -revoke pki/users/alice/alice.crt
openssl ca -config pki/ca/openssl.cnf -gencrl -out pki/ca/crl/ca.crl.pem
cat pki/ca/ca.crt pki/ca/crl/ca.crl.pem > pki/ca/ca_and_crl.pem
```

The first command changes the certificate's status in `index.txt` from `V` (valid) to `R` (revoked). The second publishes a new CRL containing its serial number. The third rebuilds the bundle used by `verify`.

## 4. Test scenario and results

The scenario was run with `./pki.sh demo`. All times are GMT.

### 4.1 CA creation

```
subject=O=Lab PKI, CN=Lab Root CA
issuer=O=Lab PKI, CN=Lab Root CA
notBefore=Nov 27 18:12:10 2026 GMT
notAfter=Nov 24 18:12:10 2036 GMT
                Public-Key: (4096 bit)
```

**Result:** The CA has a 4096-bit key. Subject and issuer are identical, which confirms the certificate is self-signed. Validity is 10 years (27 Nov 2026 to 24 Nov 2036, i.e. 3650 days). ✔

### 4.2 User certificates

| | alice | bob |
|---|---|---|
| Subject | `O=Lab PKI, CN=alice` | `O=Lab PKI, CN=bob` |
| Issuer | `O=Lab PKI, CN=Lab Root CA` | `O=Lab PKI, CN=Lab Root CA` |
| Serial | 1000 | 1001 |
| Not before | Nov 27 18:12:10 2026 | Nov 27 18:12:11 2026 |
| Not after | Nov 27 18:12:10 2027 | Nov 27 18:12:11 2027 |
| Public key | 2048 bit | 2048 bit |

**Result:** Both certificates were issued by the CA, have 2048-bit keys, are valid for exactly 365 days, and received consecutive serial numbers. ✔

### 4.3 Signing and verifying the original document

The file `document.txt` was signed by alice (`document.txt.sig`, 256 bytes), then verified:

```
.../alice.crt: OK
Verified OK
SIGNATURE VALID and certificate trusted.
```

**Result:** The certificate chain check passed (`OK`) and the signature check passed (`Verified OK`). ✔

### 4.4 Negative test 1: modified document

One line was appended to `document.txt` and verification was repeated with the original signature:

```
.../alice.crt: OK
Verification failure
...error:02000068:rsa routines:ossl_rsa_verify:bad signature...
SIGNATURE INVALID (file modified or wrong signer).
```

**Result:** The certificate is still valid (`OK`), but the signature **fails**. The hash of the modified file no longer matches the hash inside the signature, so the signature protects the **integrity** of the document. ✔ (The file was then restored.)

### 4.5 Negative test 2: wrong signer

Verification of alice's signature was attempted using **bob's** certificate:

```
.../bob.crt: OK
Verification failure
...error:0200008A:rsa routines:RSA_padding_check_PKCS1_type_1:invalid padding...
SIGNATURE INVALID (file modified or wrong signer).
```

**Result:** Bob's certificate is valid, but his public key cannot open a signature made with alice's private key, so verification fails. This shows that a signature is bound to the **identity** of the signer (authenticity). ✔

### 4.6 Revocation

```
Revoking Certificate 1000.
Database updated

Revoked Certificates:
    Serial Number: 1000
        Revocation Date: Nov 27 18:12:11 2026 GMT
    Signature Algorithm: sha256WithRSAEncryption
```

**Result:** Alice's certificate (serial 1000) was revoked and appears in the new CRL, which is itself signed by the CA with `sha256WithRSAEncryption`. ✔

### 4.7 Verification after revocation

```
O=Lab PKI, CN=alice
error 23 at 0 depth lookup: certificate revoked
error .../alice.crt: verification failed
SIGNATURE NOT TRUSTED: certificate is invalid or revoked.
```

**Result:** Verification now stops at Part 1. OpenSSL reports `error 23: certificate revoked`, so alice's signatures are no longer trusted even though the certificate has not expired and the signature itself is mathematically intact. ✔

### 4.8 Final state of the CA database (`./pki.sh list`)

```
R   271127181210Z  261127181211Z  1000  unknown  /O=Lab PKI/CN=alice
V   271127181211Z                 1001  unknown  /O=Lab PKI/CN=bob
```

Fields: status, expiry date, revocation date (only for `R`), serial, file (`unknown`), subject. Alice is **R** (revoked at 27 Nov 2026 18:12:11), and bob is still **V** (valid, expires 27 Nov 2027).

### 4.9 Remark on the extra error lines

In the failed verifications, OpenSSL printed an additional line, `inner_evp_generic_fetch: unsupported ... Algorithm (dgst : 0)`. This is a diagnostic from OpenSSL 3's provider system left in the error queue. It does not change the outcome. The decisive messages are `Verification failure` and `bad signature` / `invalid padding`, which are the expected results for those two tests.

## 5. Summary of results

| Test | Expected | Obtained |
|---|---|---|
| CA key / certificate | 4096 bit, 3650 days, self-signed | ✔ |
| User keys / certificates | ≥ 2048 bit, 365 days, signed by CA | ✔ |
| Valid signature | `Verified OK` | ✔ |
| Modified file | verification fails | ✔ |
| Wrong signer's certificate | verification fails | ✔ |
| Revoked certificate | `certificate revoked` | ✔ |

## 6. Conclusions

An internal PKI was built entirely with OpenSSL: a root CA, certificate issuance for users, file signing, signature verification and certificate revocation. The tests show the main security properties of digital signatures:

- **Integrity**: any change to the file invalidates the signature.
- **Authenticity**: only the holder of the matching private key can produce a signature that verifies with the user's certificate.
- **Trust**: the CA vouches for the link between a public key and an identity, so verifiers only need to trust the CA certificate.
- **Revocation**: the CA can withdraw trust before a certificate's expiry using a CRL.

**Limitations of this lab setup.** The private keys are stored unencrypted for simplicity, whereas a production CA would protect its key with a passphrase or a hardware module. Revocation relies on the verifier having an up-to-date CRL.

## Appendix: files

- `pki.sh`: the automation script (all commands above)
- `pki/ca/ca.crt`: CA certificate
- `pki/users/*/*.crt`: user certificates
- `pki/ca/crl/ca.crl.pem`: Certificate Revocation List
- `pki/document.txt`, `pki/document.txt.sig`: signed document and its signature
