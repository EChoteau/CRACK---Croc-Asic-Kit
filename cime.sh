#!/usr/bin/env bash
# Trouve une machine cimeldXX joignable et s'en sert de rebond vers cimeops20.
# Usage : ./cimeops.sh            (connexion interactive)
#         ./cimeops.sh commande   (lance une commande sur cimeops20)

LOGIN_REBOND="xph3app603"
DOMAINE_REBOND="cime.inpg.fr"
CIBLE="opensource@cimeops20.cime.grenoble-inp.fr"

PREFEREES=""     # machines à essayer avant les autres (ex. "27"), vide = aucune
DEBUT=24        # machines testées dans l'ordre croissant, de DEBUT à FIN
FIN=40
TIMEOUT=3        # secondes d'attente par machine

port22_ouvert() {
  if command -v nc >/dev/null 2>&1; then
    nc -z -w "$TIMEOUT" "$1" 22 >/dev/null 2>&1
  else
    timeout "$TIMEOUT" bash -c "exec 3<>/dev/tcp/$1/22" 2>/dev/null
  fi
}

for n in $PREFEREES $(seq -w "$DEBUT" "$FIN"); do
  hote="cimeld$(printf '%02d' "$((10#$n))").$DOMAINE_REBOND"
  printf 'Test %-28s ' "$hote"
  if port22_ouvert "$hote"; then
    echo "OK"
    echo "-> rebond via $hote"
    exec ssh -Y -C -c aes128-gcm@openssh.com \
      -J "$LOGIN_REBOND@$hote" "$CIBLE" "$@"
  else
    echo "injoignable"
  fi
done

echo "Aucune machine cimeld joignable entre $DEBUT et $FIN." >&2
exit 1
