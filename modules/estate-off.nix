{ estate-lib-shutdown, ... }:
# modules/estate-off.nix — this box in the estate's shutdown (manamesh ADR-0026 and its amendments of
# 2026-11-14, [[fleet-off-button]]). forgebee's run logs in as the user `estate-off` and sends one
# word: `off` powers this box off, and `ready`, which its check sends around the clock, changes
# nothing and says whether an `off` would work (estate-lib's estate-off.nix). It replaced this
# repo's copy of the retired reaper's user, modules/reaper-target.nix.
#
# `off` is a plain poweroff: the box holds no state, and a job the runner was on is queued again.
#
# ⚠ The module comes from a second pin of estate-lib, `estate-lib-shutdown` (flake.nix has the
# reason): when this repo's first pin moves, the import below reads `estate-lib` and that input goes.
#
# Reading it — `ready` changes nothing, so it may be tried:
#
#   cat /etc/ssh/authorized_keys.d/estate-off      # the one key and its forced command
#   sudo -l -U estate-off                          # the one command sudo allows it
#   sudo -u estate-off env SSH_ORIGINAL_COMMAND=ready estate-off-dispatch
{
  imports = [ "${estate-lib-shutdown}/estate-off.nix" ];

  manamesh.estateOff = {
    enable = true;
    # The public half of forgebee's run key. Its home is manamesh's control/estate-off/order.json
    # (`runner.key`), and this is a copy: a new key there moves this line, and until it does
    # forgebee's check names this box (that folder's README).
    authorizedKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAINYOFHxMx6qz+CPXVwg+2qtTSD6v72KR3oW4sb447jA9 estate-off@forgebee";
  };
}
