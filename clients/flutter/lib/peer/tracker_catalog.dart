import 'peer_routes.dart';

// Route-compatible entries from the original Android tracker catalog.
const trackerCatalog = <PeerRoute, List<String>>{
  PeerRoute.direct: [
    'https://tr.nyacat.pw:443/announce',
    'https://tracker.tamersunion.org:443/announce',
    'https://tracker.renfei.net:443/announce',
    'https://tracker.opentrackr.org:443/announce',
    'udp://tracker.qu.ax:6969/announce',
    'udp://tracker.bittor.pw:1337/announce',
    'udp://tracker.torrent.eu.org:451/announce',
    'udp://open.stealth.si:80/announce',
    'udp://tracker2.dler.org:80/announce',
    'udp://tracker.cyberia.is:6969/announce',
    'udp://tracker.opentrackr.org:1337/announce',
  ],
  PeerRoute.yggdrasil: [
    'udp://[202:68d0:f0d5:b88d:1d1a:555e:2f6b:3148]:6969/announce',
    'udp://[201:23a4:4941:da9e:b18a:eb2a:c22c:c4a6]:6969/announce',
    'http://[200:1e2f:e608:eb3a:2bf:1e62:87ba:e2f7]:80/announce',
    'http://[21e:6565:9c87:a49d:dafa:92c1:b33f:f21]:1337/announce',
    'http://[202:68d0:f0d5:b88d:1d1a:555e:2f6b:3148]:6969/announce',
    'http://[316:c51a:62a3:8b9::5]/announce',
  ],
};
