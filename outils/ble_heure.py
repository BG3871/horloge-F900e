"""Lit ou règle l'heure de l'écran ERGO920 en Bluetooth, depuis un PC (Linux, Windows, macOS).
Reads or sets the ERGO920 display clock over Bluetooth, from a PC.

Usage (pip install bleak ; écran appairé au PC, voir README.md) :
  python ble_heure.py lire
  python ble_heure.py regler

L'heure de l'écran (DISPLAY_TIME) est un entier 32 bits, octet de poids faible en premier :
secondes depuis 1970 en heure locale, sans fuseau (voir docs/protocole.md).
Seules deux trames peuvent être envoyées : GET_DISPLAY_TIME_RAW et SET_TIME.
"""
import asyncio
import sys
import time
from datetime import datetime, timedelta
from pathlib import Path

from bleak import BleakClient, BleakScanner
from bleak.exc import BleakError

NOM = "ERGO920"
ECRITURE = "e2840002-b992-e303-e0a9-ff0e24dccbff"
NOTIF = "e2840003-b992-e303-e0a9-ff0e24dccbff"
LIRE = bytes.fromhex("010400000006")      # GET_DISPLAY_TIME_RAW
REGLER = bytes.fromhex("020400000001")    # SET_TIME, suivi de 4 octets
EPOQUE = datetime(1970, 1, 1)
SAUVEGARDES = Path.cwd()  # l'heure lue avant chaque réglage y est sauvegardée


class Erreur(Exception):
    pass


def trame_regler(valeur):
    return REGLER + valeur.to_bytes(4, "little", signed=True)


def verifier_trame(trame):
    """Refuse toute trame autre que la lecture de l'heure ou SET_TIME."""
    if trame == LIRE or (len(trame) == 10 and trame[:6] == REGLER):
        return
    raise Erreur(f"trame refusée : {trame.hex()}")


def decoder(reponse, entete):
    if len(reponse) < 10 or reponse[:6] != entete:
        raise Erreur(f"réponse inattendue : {reponse.hex()}")
    return int.from_bytes(reponse[6:10], "little", signed=True)


def maintenant_compteur():
    """Heure locale du PC au même format que l'écran (secondes depuis 1970, sans fuseau)."""
    return (datetime.now() - EPOQUE).total_seconds()


class Ecran:
    def __init__(self, client):
        self.client = client
        self.file = asyncio.Queue()

    async def __aenter__(self):
        await self.client.start_notify(NOTIF, lambda _, d: self.file.put_nowait(bytes(d)))
        return self

    async def __aexit__(self, *_):
        await self.client.stop_notify(NOTIF)

    async def envoyer(self, trame, attendre=True):
        verifier_trame(trame)
        while not self.file.empty():
            self.file.get_nowait()
        await self.client.write_gatt_char(ECRITURE, trame, response=True)
        if not attendre:
            return None
        fin = time.monotonic() + 3  # timeout de la définition SET_TIME
        while True:
            reste = fin - time.monotonic()
            if reste <= 0:
                raise Erreur(f"pas de réponse en 3 s à {trame.hex()}")
            try:
                reponse = await asyncio.wait_for(self.file.get(), reste)
            except asyncio.TimeoutError:
                continue
            if set(reponse) != {0xFF}:  # trames FF…FF ignorées par l'appli
                return reponse


async def connecter():
    print(f"Recherche de l'écran {NOM}… (téléphone et appli Decathlon déconnectés)")
    appareil = await BleakScanner.find_device_by_filter(
        lambda d, ad: (d.name or ad.local_name or "").startswith(NOM), timeout=20)
    if appareil is None:
        raise Erreur(f"aucun appareil {NOM}* trouvé en 20 s (vélo allumé ? téléphone déconnecté ?)")
    print(f"Trouvé : {appareil.name} [{appareil.address}]")
    return BleakClient(appareil)


async def lire_heure(ecran):
    reponse = await ecran.envoyer(LIRE)
    ref = datetime.now()
    return decoder(reponse, LIRE), reponse, ref


def afficher(valeur, reponse, ref):
    t_ecran = EPOQUE + timedelta(seconds=valeur)
    print(f"Trame reçue    : {reponse.hex(' ')}")
    print(f"Écran          : {t_ecran:%Y-%m-%d %H:%M:%S}  (valeur {valeur})")
    print(f"PC (référence) : {ref:%Y-%m-%d %H:%M:%S}")
    print(f"Écart          : {(t_ecran - ref).total_seconds():+.0f} s")
    return t_ecran


async def cmd_lire():
    async with await connecter() as client, Ecran(client) as ecran:
        valeur, reponse, ref = await lire_heure(ecran)
    afficher(valeur, reponse, ref)


async def cmd_regler():
    async with await connecter() as client, Ecran(client) as ecran:
        valeur, reponse, ref = await lire_heure(ecran)
    print("Heure actuelle (sauvegarde) :")
    afficher(valeur, reponse, ref)
    sauvegarde = SAUVEGARDES / f"sauvegarde-heure-{ref:%Y%m%d-%H%M%S}.txt"
    sauvegarde.write_text(f"{ref:%Y-%m-%d %H:%M:%S} PC ; trame {reponse.hex()} ; DISPLAY_TIME {valeur}\n")
    print(f"Sauvegardée dans {sauvegarde}")

    if input("\nRégler l'écran sur l'heure locale du PC ? Taper « oui » : ").strip() != "oui":
        print("Abandon, rien n'a été écrit.")
        return

    async with await connecter() as client, Ecran(client) as ecran:
        cible = int(maintenant_compteur()) + 2           # début d'une seconde à venir
        await asyncio.sleep(max(0.0, cible - maintenant_compteur()))
        trame = trame_regler(cible)
        print(f"Envoi de {trame.hex(' ')} ({EPOQUE + timedelta(seconds=cible):%Y-%m-%d %H:%M:%S})")
        # l'écran ne répond pas à SET_TIME : seule la relecture fait foi
        await ecran.envoyer(trame, attendre=False)
        await asyncio.sleep(2)
        valeur, reponse, ref = await lire_heure(ecran)
    print("\nRelecture :")
    t_ecran = afficher(valeur, reponse, ref)
    if abs((t_ecran - ref).total_seconds()) > 2:
        raise Erreur("l'heure relue ne correspond pas à l'heure écrite (écart > 2 s)")
    print("Réglage vérifié.")


def main():
    args = sys.argv[1:]
    try:
        if args == ["lire"]:
            asyncio.run(cmd_lire())
        elif args == ["regler"]:
            asyncio.run(cmd_regler())
        else:
            sys.exit(__doc__)
    except Erreur as e:
        sys.exit(f"ERREUR : {e}")
    except BleakError as e:
        sys.exit(f"ERREUR Bluetooth : {e}\n(écran déjà connecté à un téléphone ? appairage nécessaire ?)")


if __name__ == "__main__":
    main()
