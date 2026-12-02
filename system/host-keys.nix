# Each host's public SSH host key (/etc/ssh/ssh_host_ed25519_key.pub), so
# ssh, including root's for remote builds, knows the machines without asking.
# A reinstall makes a new key: update it here.
{
  thinkpad = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAICbQhiz+ZXXvudMctlM1ViraKs/eZU7SC6FLU69SXdoT";
  pc = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIIhQo2IPag4LMEfcFM9kOBONWDqWTNcc3mGg6kSGYJqy";
}
