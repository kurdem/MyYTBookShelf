# Toolauswahl und Plattform

Stand: 2026-11-28.

## Anforderungen

- Hörbücher von YouTube herunterladen, automatisiert
- Verwaltung: Metadaten, Cover, Kapitel, Hörfortschritt, mehrere Benutzer
- Offline-Nutzung auf iOS mit einer fertigen App
- Containerbasiert, selbst gehostet

## Geprüfte Download-Tools

| Tool | Prinzip | Bewertung |
|---|---|---|
| **Pinchflat** ✅ | Überwacht Kanäle und Playlists per yt-dlp, kann nur Audio laden, liefert RSS-Feeds; ein Container ohne externe DB | gewählt: Web-Oberfläche, Profile, Ablage frei steuerbar |
| Podsync / Podsync Web | Kanal oder Playlist wird zum Podcast-Feed | braucht einen YouTube-API-Key, Verwaltung nur als Feed |
| ytdl-sub | YAML-Abos, Metadaten für Mediaserver | ohne Web-Oberfläche, gut automatisierbar |
| Tubefeed | bindet YouTube direkt in ABS als Podcast ein | braucht einen API-Key, Hörbücher laufen dann als Podcast |
| vod2pod-rss | Feed mit Transcoding on the fly | speichert nichts lokal, für Offline nur über die App |

## Verwaltung und iOS

**Audiobookshelf** übernimmt die Verwaltung: Metadaten-Match, Serien, Kapitel, Fortschritt, mehrere Benutzer mit Rechten
pro Bibliothek und Tag. Native iOS-Clients mit Offline-Download (alle von Drittanbietern):

| App | Hinweis |
|---|---|
| AudioBooth | kostenlos mit In-App-Käufen, Apple-Watch-App |
| ShelfPlayer | kostenpflichtig, aktuell iOS 26+ |
| Fable Frog | CarPlay, Admin-Funktionen |
| Prosody, Audra, LectorLibros | weitere Alternativen |

Verworfen: nur der Pinchflat-RSS-Feed in einer Standard-Podcast-App. Manche Podcast-Apps holen Feeds über eigene Server
und erreichen dann keinen nur intern erreichbaren Feed *(ungeprüft je App)*. Außerdem fehlt dabei eine Verwaltung von Hörbüchern.

## Plattform: Proxmox

| Variante | Bewertung |
|---|---|
| **Debian-VM + Docker Compose** ✅ | empfohlen. Proxmox rät generell dazu, Docker in einer VM zu betreiben |
| LXC mit Nesting + Docker | geht mit weniger Overhead, ist aber Container im Container |
| Native OCI-Images (PVE 9.1) | noch Tech Preview. Die Layer werden beim Anlegen zu einem Root-Dateisystem zusammengefasst, ein einfaches Update ist nicht möglich. Für Pinchflat ungeeignet, weil yt-dlp häufige Updates braucht |

Kein Einzel-Container mit beiden Diensten: Das würde Supervisor und Updates selbst pflegen bedeuten und die Upstream-Images ersetzen.

## Speicher

- Die Bibliothek liegt auf einer separaten Daten-Disk (`scsi1`). Deren Größe ist die harte Obergrenze. Läuft sie voll, bleibt das System lauffähig.
- Grobe eigene Schätzung: YouTube-Audio als m4a hat meist etwa 128 kbit/s, das sind rund 58 MB pro Stunde. Ein 10-Stunden-Buch hat also etwa 0,6 GB.
- Monitoring ist nicht Teil des Repos und über Home Assistant geplant.
  Weitere Optionen: `df`-Cron mit ntfy/Apprise, Proxmox-Metrikserver mit Grafana, `node_exporter` mit Prometheus (Pinchflat hat eine eigene Wiki-Seite zu Prometheus).

## Quellen

- [Pinchflat](https://github.com/kieraneglin/pinchflat) · [Podsync](https://github.com/mxpv/podsync) · [ytdl-sub](https://ytdl-sub.readthedocs.io/) · [Tubefeed](https://pypi.org/project/tubefeed/) · [vod2pod-rss](https://github.com/madiele/vod2pod-rss)
- [ShelfPlayer](https://apps.apple.com/app/id6475221163) · [AudioBooth](https://apps.apple.com/app/id6753017503) · [Fable Frog](https://apps.apple.com/app/id6760953386)
- [Proxmox VE 9.1 Pressemitteilung (OCI)](https://proxmox.com/de/ueber-uns/details-unternehmen/pressemitteilungen/proxmox-virtual-environment-9-1)
- [Proxmox Forum: Docker in VM empfohlen](https://forum.proxmox.com/goto/post?id=817591)
- [raymii.org: OCI-Container in PVE 9.1 (Update-Einschränkung)](https://raymii.org/s/tutorials/Finally_run_Docker_containers_natively_in_Proxmox_9.1.html)
