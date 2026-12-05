# nix-grpc-store build farm PKI

Certificates for the build farm in `modules/nixos/nix-farm.nix`
(see https://github.com/Mic92/nix-grpc-store/blob/main/docs/farm.md).

- `ca.crt` is the farm CA (public). Clients and nodes trust it.
- `ca.key.age` is the CA private key. It is encrypted to the user keys only,
  so no host can read it. You only need it to issue certificates.
- `<name>.crt` and `<name>.key.age` are the leaf certificates. Every key is
  a P-256 PKCS#8 key encrypted to `everyone`.

The CN decides the access role:

- `worker-<host>` is a builder's server and client certificate. The SANs must
  include the nebula IP from `network.json`, because that is the `advertise`
  address envoy dials.
- `lb-<host>` is envoy on the scheduler host. Envoy uses it as the
  client-facing listener certificate and when it talks to the nodes.
- `ci-<host>` is a client host's certificate for the grpc:// build hook. The
  scheduler shares build slots per CN, which means per host.

## Issue a certificate

The shell below assumes `ext.cnf` contains the following:

```ini
[leaf]
basicConstraints=critical,CA:FALSE
keyUsage=critical,digitalSignature,keyEncipherment
extendedKeyUsage=serverAuth,clientAuth
subjectKeyIdentifier=hash
authorityKeyIdentifier=keyid
subjectAltName=$ENV::SAN
```

Then, from `secrets/`:

```bash
agenix -d nix-farm/ca.key.age > /tmp/ca.key
name=ci-newhost
openssl ecparam -name prime256v1 -genkey -noout | openssl pkcs8 -topk8 -nocrypt -out /tmp/$name.key
openssl req -new -key /tmp/$name.key -subj "/CN=$name" -out /tmp/$name.csr
SAN="DNS:newhost.nebula.thehellings.com" openssl x509 -req -in /tmp/$name.csr \
  -CA nix-farm/ca.crt -CAkey /tmp/ca.key -CAcreateserial -days 3650 -sha256 \
  -extfile ext.cnf -extensions leaf -out nix-farm/$name.crt
# add "nix-farm/$name.key.age".publicKeys = everyone; to secrets.nix, then:
agenix -e nix-farm/$name.key.age < /tmp/$name.key
shred -u /tmp/ca.key /tmp/$name.key /tmp/$name.csr
```

A new NixOS host that is not a builder gets `greg.nix-farm.client.enable` from
the baseline. That host needs `ci-<host>.crt` and `ci-<host>.key.age`, or it
must set `greg.nix-farm.client.enable = false;`.
