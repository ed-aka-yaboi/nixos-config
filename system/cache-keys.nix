# Each host's public key for signing its Nix cache (system/nix-peers.nix).
# The secret half is made on the host at first boot, in
# /var/lib/nix-peer-cache/secret, and never leaves it. A host's cache is
# used by the others only once its key is listed here; read it with
#   ssh ts.<host> cat /var/lib/nix-peer-cache/public
# A reinstall makes a new key: update it here.
{
  thinkpad = "thinkpad-peer-1:B0SEg9Pq3AeYP0ERErNfdp0ZOSDlZz9oLc+37ap0R88=";
  pc = "pc-peer-1:CDV9gUP4Vqc35oYQ76SEsHvGwMGycvqYch/8XL/s3Hc=";
}
