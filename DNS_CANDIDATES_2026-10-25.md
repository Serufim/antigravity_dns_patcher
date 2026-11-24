# Additional DNS candidates for Antigravity

Measured 2026-10-25 from this Mac. Research only: no system DNS, hosts, routes or application changes.

## Sources

- Malw: https://info.dns.malw.link/setup
- Zapret DNS: https://dns.zapret.moe/
- GeoHide regional nodes: https://geohide.ru/
- Astracat owner announcement: https://t.me/s/AstracatUI/796?q=%23DNS
- Discovery of Mafioznik/XyZ: https://github.com/StressOzz/Zapret-Manager (provider sites unavailable during research).
- Xbox service currently reports unavailable: https://xbox-dns.ru/
- Null's Proxy explicitly supports only Supercell: https://nullsproxy.com/
- Control D offers domain-level proxy redirection; not tested with an account: https://controld.com/features/traffic-redirection

## Method and limitations

Bootstrap A records fetched through Google DoH. Candidate DoH queries bound to physical interface en0, up to two bootstrap IPs per service. Empty results mean no usable answer in this bounded test, not proof a service is globally dead.
Transport probes use original hostname/SNI, system certificate verification and explicit candidate IP. Direct probes bind en0 while VPN stays enabled; VPN probes use current default route. This is not a full application test with VPN switched off.
Each successful transport result requires three consecutive requests: daily-cloudcode POST /v1internal:loadCodeAssist returns JSON 401 UNAUTHENTICATED; generativelanguage GET / returns an accepted HTTP status. No account credentials or generation requests sent. These probes DO NOT establish that Google's location check passes.

## Findings

- Zapret DNS: both desktop domains resolve to 83.217.211.149, transport passed direct and VPN.
- Malw: both desktop domains resolve to 179.254.166.174, transport passed VPN, failed direct.
- GeoHide EU: seven advertised addresses passed both domains direct and VPN.
- GeoHide US: only 192.255.159.241 passed both domains direct; four passed VPN.
- Malw Cloudflare Gateway is not equivalent: daily-cloudcode returned Google addresses; generativelanguage returned proxy addresses.
- Astracat: no usable DoH answers direct or through VPN in this test.
- Mafioznik: no usable direct DoH answers; via VPN both desktop domains returned 159.194.200.33, 193.233.112.67, 193.233.112.68, 193.233.112.88. These overlap the previously observed GeoHide pool, so this is not evidence of independent proxy capacity.
- XyZ dns.yo1nk.app: no bootstrap A records returned; not a usable candidate in this test.
- Additional candidates returned ordinary Google addresses for cloudcode-pa.googleapis.com; desktop support must not be confused with the IDE profile.

## Captured DNS answers

```json
[
  {
    "host": "dns.malw.link",
    "bootstrap": [
      "164.5.224.81",
      "179.254.166.171"
    ],
    "answers": {
      "cloudcode-pa.googleapis.com": [
        "172.217.112.4",
        "172.217.113.4",
        "172.217.114.4",
        "172.217.115.4",
        "172.217.116.4",
        "172.217.117.4",
        "172.217.118.4",
        "172.217.119.4"
      ],
      "daily-cloudcode-pa.googleapis.com": [
        "179.254.166.174"
      ],
      "generativelanguage.googleapis.com": [
        "179.254.166.174"
      ]
    }
  },
  {
    "host": "5u35p8m9i7.cloudflare-gateway.com",
    "bootstrap": [
      "162.159.36.20",
      "162.159.36.5"
    ],
    "answers": {
      "cloudcode-pa.googleapis.com": [
        "172.217.112.4",
        "172.217.113.4",
        "172.217.114.4",
        "172.217.115.4",
        "172.217.116.4",
        "172.217.117.4",
        "172.217.118.4",
        "172.217.119.4"
      ],
      "daily-cloudcode-pa.googleapis.com": [
        "172.217.112.4",
        "172.217.113.4",
        "172.217.114.4",
        "172.217.115.4",
        "172.217.116.4",
        "172.217.117.4",
        "172.217.118.4",
        "172.217.119.4"
      ],
      "generativelanguage.googleapis.com": [
        "185.246.223.127",
        "62.133.62.97"
      ]
    }
  },
  {
    "host": "dns.zapret.moe",
    "bootstrap": [
      "83.217.211.149"
    ],
    "answers": {
      "cloudcode-pa.googleapis.com": [
        "172.217.112.4",
        "172.217.113.4",
        "172.217.114.4",
        "172.217.115.4",
        "172.217.116.4",
        "172.217.117.4",
        "172.217.118.4",
        "172.217.119.4"
      ],
      "daily-cloudcode-pa.googleapis.com": [
        "83.217.211.149"
      ],
      "generativelanguage.googleapis.com": [
        "83.217.211.149"
      ]
    }
  },
  {
    "host": "dns.astracat.ru",
    "bootstrap": [
      "135.106.217.200"
    ],
    "answers": {
      "cloudcode-pa.googleapis.com": [],
      "daily-cloudcode-pa.googleapis.com": [],
      "generativelanguage.googleapis.com": []
    }
  },
  {
    "host": "dns.mafioznik.xyz",
    "bootstrap": [
      "103.27.157.38"
    ],
    "answers": {
      "cloudcode-pa.googleapis.com": [],
      "daily-cloudcode-pa.googleapis.com": [],
      "generativelanguage.googleapis.com": []
    }
  },
  {
    "host": "dns.yo1nk.app",
    "bootstrap": [],
    "answers": {
      "cloudcode-pa.googleapis.com": [],
      "daily-cloudcode-pa.googleapis.com": [],
      "generativelanguage.googleapis.com": []
    }
  },
  {
    "host": "eu.geohide.ru",
    "bootstrap": [
      "143.20.64.192",
      "5.175.161.3",
      "37.221.93.128",
      "5.175.161.40",
      "37.221.93.141",
      "31.25.239.132",
      "45.13.237.213"
    ],
    "answers": {
      "cloudcode-pa.googleapis.com": [
        "172.217.112.4",
        "172.217.113.4",
        "172.217.114.4",
        "172.217.115.4",
        "172.217.116.4",
        "172.217.117.4",
        "172.217.118.4",
        "172.217.119.4"
      ],
      "daily-cloudcode-pa.googleapis.com": [
        "143.20.64.192",
        "31.25.239.132",
        "37.221.93.128",
        "37.221.93.141",
        "45.13.237.213",
        "5.175.161.3",
        "5.175.161.40"
      ],
      "generativelanguage.googleapis.com": [
        "143.20.64.192",
        "31.25.239.132",
        "37.221.93.128",
        "37.221.93.141",
        "45.13.237.213",
        "5.175.161.3",
        "5.175.161.40"
      ]
    }
  },
  {
    "host": "us.geohide.ru",
    "bootstrap": [
      "192.255.159.241",
      "192.255.159.240",
      "192.3.233.253",
      "107.175.76.134"
    ],
    "answers": {
      "cloudcode-pa.googleapis.com": [
        "172.217.112.4",
        "172.217.113.4",
        "172.217.114.4",
        "172.217.115.4",
        "172.217.116.4",
        "172.217.117.4",
        "172.217.118.4",
        "172.217.119.4"
      ],
      "daily-cloudcode-pa.googleapis.com": [
        "107.175.76.134",
        "192.255.159.240",
        "192.255.159.241",
        "192.3.233.253"
      ],
      "generativelanguage.googleapis.com": [
        "107.175.76.134",
        "192.255.159.240",
        "192.255.159.241",
        "192.3.233.253"
      ]
    }
  }
]
```

## Transport results

```json
[
  {
    "host": "dns.malw.link",
    "domain": "daily-cloudcode-pa.googleapis.com",
    "ip": "179.254.166.174",
    "path": "direct",
    "ok": false,
    "seconds": null,
    "note": "/usr/bin/curl: exit 28"
  },
  {
    "host": "dns.malw.link",
    "domain": "daily-cloudcode-pa.googleapis.com",
    "ip": "179.254.166.174",
    "path": "vpn",
    "ok": true,
    "seconds": 0.347764,
    "note": "TLS/API transport OK; генерация не проверена"
  },
  {
    "host": "dns.malw.link",
    "domain": "generativelanguage.googleapis.com",
    "ip": "179.254.166.174",
    "path": "direct",
    "ok": false,
    "seconds": null,
    "note": "/usr/bin/curl: exit 28"
  },
  {
    "host": "dns.malw.link",
    "domain": "generativelanguage.googleapis.com",
    "ip": "179.254.166.174",
    "path": "vpn",
    "ok": true,
    "seconds": 0.319852,
    "note": "TLS/API transport OK; генерация не проверена"
  },
  {
    "host": "dns.zapret.moe",
    "domain": "daily-cloudcode-pa.googleapis.com",
    "ip": "83.217.211.149",
    "path": "direct",
    "ok": true,
    "seconds": 0.193295,
    "note": "TLS/API transport OK; генерация не проверена"
  },
  {
    "host": "dns.zapret.moe",
    "domain": "daily-cloudcode-pa.googleapis.com",
    "ip": "83.217.211.149",
    "path": "vpn",
    "ok": true,
    "seconds": 0.334822,
    "note": "TLS/API transport OK; генерация не проверена"
  },
  {
    "host": "dns.zapret.moe",
    "domain": "generativelanguage.googleapis.com",
    "ip": "83.217.211.149",
    "path": "direct",
    "ok": true,
    "seconds": 0.189437,
    "note": "TLS/API transport OK; генерация не проверена"
  },
  {
    "host": "dns.zapret.moe",
    "domain": "generativelanguage.googleapis.com",
    "ip": "83.217.211.149",
    "path": "vpn",
    "ok": true,
    "seconds": 0.336457,
    "note": "TLS/API transport OK; генерация не проверена"
  },
  {
    "host": "eu.geohide.ru",
    "domain": "daily-cloudcode-pa.googleapis.com",
    "ip": "143.20.64.192",
    "path": "direct",
    "ok": true,
    "seconds": 0.208713,
    "note": "TLS/API transport OK; генерация не проверена"
  },
  {
    "host": "eu.geohide.ru",
    "domain": "daily-cloudcode-pa.googleapis.com",
    "ip": "143.20.64.192",
    "path": "vpn",
    "ok": true,
    "seconds": 0.417087,
    "note": "TLS/API transport OK; генерация не проверена"
  },
  {
    "host": "eu.geohide.ru",
    "domain": "daily-cloudcode-pa.googleapis.com",
    "ip": "31.25.239.132",
    "path": "direct",
    "ok": true,
    "seconds": 0.288003,
    "note": "TLS/API transport OK; генерация не проверена"
  },
  {
    "host": "eu.geohide.ru",
    "domain": "daily-cloudcode-pa.googleapis.com",
    "ip": "31.25.239.132",
    "path": "vpn",
    "ok": true,
    "seconds": 0.334294,
    "note": "TLS/API transport OK; генерация не проверена"
  },
  {
    "host": "eu.geohide.ru",
    "domain": "daily-cloudcode-pa.googleapis.com",
    "ip": "37.221.93.128",
    "path": "direct",
    "ok": true,
    "seconds": 0.317011,
    "note": "TLS/API transport OK; генерация не проверена"
  },
  {
    "host": "eu.geohide.ru",
    "domain": "daily-cloudcode-pa.googleapis.com",
    "ip": "37.221.93.128",
    "path": "vpn",
    "ok": true,
    "seconds": 0.345457,
    "note": "TLS/API transport OK; генерация не проверена"
  },
  {
    "host": "eu.geohide.ru",
    "domain": "daily-cloudcode-pa.googleapis.com",
    "ip": "37.221.93.141",
    "path": "direct",
    "ok": true,
    "seconds": 0.187999,
    "note": "TLS/API transport OK; генерация не проверена"
  },
  {
    "host": "eu.geohide.ru",
    "domain": "daily-cloudcode-pa.googleapis.com",
    "ip": "37.221.93.141",
    "path": "vpn",
    "ok": true,
    "seconds": 0.327705,
    "note": "TLS/API transport OK; генерация не проверена"
  },
  {
    "host": "eu.geohide.ru",
    "domain": "daily-cloudcode-pa.googleapis.com",
    "ip": "45.13.237.213",
    "path": "direct",
    "ok": true,
    "seconds": 0.395572,
    "note": "TLS/API transport OK; генерация не проверена"
  },
  {
    "host": "eu.geohide.ru",
    "domain": "daily-cloudcode-pa.googleapis.com",
    "ip": "45.13.237.213",
    "path": "vpn",
    "ok": true,
    "seconds": 0.345979,
    "note": "TLS/API transport OK; генерация не проверена"
  },
  {
    "host": "eu.geohide.ru",
    "domain": "daily-cloudcode-pa.googleapis.com",
    "ip": "5.175.161.3",
    "path": "direct",
    "ok": true,
    "seconds": 0.273556,
    "note": "TLS/API transport OK; генерация не проверена"
  },
  {
    "host": "eu.geohide.ru",
    "domain": "daily-cloudcode-pa.googleapis.com",
    "ip": "5.175.161.3",
    "path": "vpn",
    "ok": true,
    "seconds": 0.339952,
    "note": "TLS/API transport OK; генерация не проверена"
  },
  {
    "host": "eu.geohide.ru",
    "domain": "daily-cloudcode-pa.googleapis.com",
    "ip": "5.175.161.40",
    "path": "direct",
    "ok": true,
    "seconds": 0.235744,
    "note": "TLS/API transport OK; генерация не проверена"
  },
  {
    "host": "eu.geohide.ru",
    "domain": "daily-cloudcode-pa.googleapis.com",
    "ip": "5.175.161.40",
    "path": "vpn",
    "ok": true,
    "seconds": 0.408914,
    "note": "TLS/API transport OK; генерация не проверена"
  },
  {
    "host": "eu.geohide.ru",
    "domain": "generativelanguage.googleapis.com",
    "ip": "143.20.64.192",
    "path": "direct",
    "ok": true,
    "seconds": 0.215175,
    "note": "TLS/API transport OK; генерация не проверена"
  },
  {
    "host": "eu.geohide.ru",
    "domain": "generativelanguage.googleapis.com",
    "ip": "143.20.64.192",
    "path": "vpn",
    "ok": true,
    "seconds": 0.339889,
    "note": "TLS/API transport OK; генерация не проверена"
  },
  {
    "host": "eu.geohide.ru",
    "domain": "generativelanguage.googleapis.com",
    "ip": "31.25.239.132",
    "path": "direct",
    "ok": true,
    "seconds": 0.283412,
    "note": "TLS/API transport OK; генерация не проверена"
  },
  {
    "host": "eu.geohide.ru",
    "domain": "generativelanguage.googleapis.com",
    "ip": "31.25.239.132",
    "path": "vpn",
    "ok": true,
    "seconds": 0.349948,
    "note": "TLS/API transport OK; генерация не проверена"
  },
  {
    "host": "eu.geohide.ru",
    "domain": "generativelanguage.googleapis.com",
    "ip": "37.221.93.128",
    "path": "direct",
    "ok": true,
    "seconds": 0.207237,
    "note": "TLS/API transport OK; генерация не проверена"
  },
  {
    "host": "eu.geohide.ru",
    "domain": "generativelanguage.googleapis.com",
    "ip": "37.221.93.128",
    "path": "vpn",
    "ok": true,
    "seconds": 0.360025,
    "note": "TLS/API transport OK; генерация не проверена"
  },
  {
    "host": "eu.geohide.ru",
    "domain": "generativelanguage.googleapis.com",
    "ip": "37.221.93.141",
    "path": "direct",
    "ok": true,
    "seconds": 0.194222,
    "note": "TLS/API transport OK; генерация не проверена"
  },
  {
    "host": "eu.geohide.ru",
    "domain": "generativelanguage.googleapis.com",
    "ip": "37.221.93.141",
    "path": "vpn",
    "ok": true,
    "seconds": 0.643108,
    "note": "TLS/API transport OK; генерация не проверена"
  },
  {
    "host": "eu.geohide.ru",
    "domain": "generativelanguage.googleapis.com",
    "ip": "45.13.237.213",
    "path": "direct",
    "ok": true,
    "seconds": 0.204356,
    "note": "TLS/API transport OK; генерация не проверена"
  },
  {
    "host": "eu.geohide.ru",
    "domain": "generativelanguage.googleapis.com",
    "ip": "45.13.237.213",
    "path": "vpn",
    "ok": true,
    "seconds": 0.345519,
    "note": "TLS/API transport OK; генерация не проверена"
  },
  {
    "host": "eu.geohide.ru",
    "domain": "generativelanguage.googleapis.com",
    "ip": "5.175.161.3",
    "path": "direct",
    "ok": true,
    "seconds": 0.246369,
    "note": "TLS/API transport OK; генерация не проверена"
  },
  {
    "host": "eu.geohide.ru",
    "domain": "generativelanguage.googleapis.com",
    "ip": "5.175.161.3",
    "path": "vpn",
    "ok": true,
    "seconds": 0.338184,
    "note": "TLS/API transport OK; генерация не проверена"
  },
  {
    "host": "eu.geohide.ru",
    "domain": "generativelanguage.googleapis.com",
    "ip": "5.175.161.40",
    "path": "direct",
    "ok": true,
    "seconds": 0.210271,
    "note": "TLS/API transport OK; генерация не проверена"
  },
  {
    "host": "eu.geohide.ru",
    "domain": "generativelanguage.googleapis.com",
    "ip": "5.175.161.40",
    "path": "vpn",
    "ok": true,
    "seconds": 0.355095,
    "note": "TLS/API transport OK; генерация не проверена"
  },
  {
    "host": "us.geohide.ru",
    "domain": "daily-cloudcode-pa.googleapis.com",
    "ip": "107.175.76.134",
    "path": "direct",
    "ok": false,
    "seconds": null,
    "note": "/usr/bin/curl: exit 28"
  },
  {
    "host": "us.geohide.ru",
    "domain": "daily-cloudcode-pa.googleapis.com",
    "ip": "107.175.76.134",
    "path": "vpn",
    "ok": true,
    "seconds": 3.33846,
    "note": "TLS/API transport OK; генерация не проверена"
  },
  {
    "host": "us.geohide.ru",
    "domain": "daily-cloudcode-pa.googleapis.com",
    "ip": "192.255.159.240",
    "path": "direct",
    "ok": false,
    "seconds": null,
    "note": "/usr/bin/curl: exit 28"
  },
  {
    "host": "us.geohide.ru",
    "domain": "daily-cloudcode-pa.googleapis.com",
    "ip": "192.255.159.240",
    "path": "vpn",
    "ok": true,
    "seconds": 0.363117,
    "note": "TLS/API transport OK; генерация не проверена"
  },
  {
    "host": "us.geohide.ru",
    "domain": "daily-cloudcode-pa.googleapis.com",
    "ip": "192.255.159.241",
    "path": "direct",
    "ok": true,
    "seconds": 0.483225,
    "note": "TLS/API transport OK; генерация не проверена"
  },
  {
    "host": "us.geohide.ru",
    "domain": "daily-cloudcode-pa.googleapis.com",
    "ip": "192.255.159.241",
    "path": "vpn",
    "ok": true,
    "seconds": 0.346675,
    "note": "TLS/API transport OK; генерация не проверена"
  },
  {
    "host": "us.geohide.ru",
    "domain": "daily-cloudcode-pa.googleapis.com",
    "ip": "192.3.233.253",
    "path": "direct",
    "ok": false,
    "seconds": null,
    "note": "/usr/bin/curl: exit 28"
  },
  {
    "host": "us.geohide.ru",
    "domain": "daily-cloudcode-pa.googleapis.com",
    "ip": "192.3.233.253",
    "path": "vpn",
    "ok": true,
    "seconds": 0.340934,
    "note": "TLS/API transport OK; генерация не проверена"
  },
  {
    "host": "us.geohide.ru",
    "domain": "generativelanguage.googleapis.com",
    "ip": "107.175.76.134",
    "path": "direct",
    "ok": false,
    "seconds": null,
    "note": "/usr/bin/curl: exit 28"
  },
  {
    "host": "us.geohide.ru",
    "domain": "generativelanguage.googleapis.com",
    "ip": "107.175.76.134",
    "path": "vpn",
    "ok": true,
    "seconds": 0.348806,
    "note": "TLS/API transport OK; генерация не проверена"
  },
  {
    "host": "us.geohide.ru",
    "domain": "generativelanguage.googleapis.com",
    "ip": "192.255.159.240",
    "path": "direct",
    "ok": false,
    "seconds": null,
    "note": "/usr/bin/curl: exit 28"
  },
  {
    "host": "us.geohide.ru",
    "domain": "generativelanguage.googleapis.com",
    "ip": "192.255.159.240",
    "path": "vpn",
    "ok": true,
    "seconds": 0.356608,
    "note": "TLS/API transport OK; генерация не проверена"
  },
  {
    "host": "us.geohide.ru",
    "domain": "generativelanguage.googleapis.com",
    "ip": "192.255.159.241",
    "path": "direct",
    "ok": true,
    "seconds": 0.990069,
    "note": "TLS/API transport OK; генерация не проверена"
  },
  {
    "host": "us.geohide.ru",
    "domain": "generativelanguage.googleapis.com",
    "ip": "192.255.159.241",
    "path": "vpn",
    "ok": true,
    "seconds": 0.367565,
    "note": "TLS/API transport OK; генерация не проверена"
  },
  {
    "host": "us.geohide.ru",
    "domain": "generativelanguage.googleapis.com",
    "ip": "192.3.233.253",
    "path": "direct",
    "ok": false,
    "seconds": null,
    "note": "/usr/bin/curl: exit 28"
  },
  {
    "host": "us.geohide.ru",
    "domain": "generativelanguage.googleapis.com",
    "ip": "192.3.233.253",
    "path": "vpn",
    "ok": true,
    "seconds": 4.84171,
    "note": "TLS/API transport OK; генерация не проверена"
  }
]
```
