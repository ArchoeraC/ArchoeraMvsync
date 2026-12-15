// 临时联调脚本（不入库）：验证 KW 协议层各接口的真实解析。
import 'dart:io';

import 'package:archoera_mvsync/apis/kuwo/core/crypto.dart';
import 'package:archoera_mvsync/apis/kuwo/modules/library.dart';
import 'package:archoera_mvsync/apis/kuwo/modules/login.dart';
import 'package:archoera_mvsync/apis/kuwo/modules/lyric.dart';
import 'package:archoera_mvsync/apis/kuwo/modules/search.dart';
import 'package:archoera_mvsync/apis/kuwo/modules/song_url.dart';

Future<void> main() async {
  // 1) DES 已知向量：key "MUSIC.*#" 对明文 "12345678" 的结果与服务端无关，只打印便于比对
  stdout.writeln('q(login) = ${kwEncodeParam("a=1", kwLoginKey)}…');

  // 2) 搜索
  final songs = await kwSearchSongs('晴天 周杰伦', page: 0, limit: 5);
  for (final s in songs.items) {
    stdout.writeln('song ${s.rid} ${s.name} / ${s.artist} / ${s.album} '
        '${s.duration}s mInfo=${s.mInfo.isEmpty ? "-" : "有"} pay=${s.pay}');
  }
  final albums = await kwSearchAlbums('叶惠美', limit: 3);
  stdout.writeln('albums ${albums.items.map((a) => "${a.id}:${a.name}:${a.trackCount}").join(", ")}');
  final artists = await kwSearchArtists('周杰伦', limit: 3);
  stdout.writeln('artists ${artists.items.map((a) => "${a.id}:${a.name}:${a.songCount}").join(", ")}');
  final playlists = await kwSearchPlaylists('晴天', limit: 3);
  stdout.writeln('playlists ${playlists.items.map((a) => "${a.id}:${a.name}:${a.trackCount}").join(", ")}');

  // 3) 详情
  final album = await kwAlbumDetail('1293');
  stdout.writeln('album meta=${album.meta?.name}/${album.meta?.artist} songs=${album.songs.length}');
  final artistSongs = await kwArtistSongs('336', limit: 5);
  stdout.writeln('artist songs=${artistSongs.items.length} total=${artistSongs.total}');
  final artistInfo = await kwArtistInfo('336');
  stdout.writeln('artist info=${artistInfo?.name} ${artistInfo?.cover}');
  final pl = await kwPlaylistDetail('3689572335', limit: 5);
  stdout.writeln('playlist=${pl.name} ${pl.trackCount} songs=${pl.songs.length}');

  // 4) 榜单
  final ranks = await kwRankList();
  stdout.writeln('ranks=${ranks.length} e.g. ${ranks.take(3).map((r) => "${r.id}:${r.name}").join(", ")}');
  final hot = await kwHotSongs(limit: 5);
  stdout.writeln('hot=${hot.length} e.g. ${hot.take(3).map((s) => s.name).join(", ")}');

  // 5) 取流（免登录 + DES 无账号态）
  final rid = songs.items.first.rid;
  final plain = await kwFetchPlain(rid: rid, quality: 'lq');
  stdout.writeln('plain lq: ${plain?.level} ${plain?.format} ${plain?.url.substring(0, 40)}');
  final signed = await kwFetchSigned(rid: rid, quality: "hq");
  stdout.writeln('signed lq: ${signed?.level} ${signed?.format} ${signed?.url.substring(0, 40)}');

  // 6) 歌词
  final lrc = await kwLyricByRid(rid);
  stdout.writeln('lrc isEmpty=${lrc?.isEmpty} rich=${lrc?.rich.split('\n').take(2).join(' | ')}');

  // 7) 评论
  final comments = await kwComments(rid, limit: 3);
  stdout.writeln('comments=${comments.list.length}/${comments.total} '
      '${comments.list.take(2).map((c) => c.userName).join(", ")}');

  // 8) 扫码
  final qr = await kwQrStart();
  stdout.writeln('qr token=${qr.token.substring(0, 8)}… bytes=${qr.qrImage.length}');
  final poll = await kwQrPoll(qr.token);
  stdout.writeln('qr poll=${poll.state}');
  exit(0);
}
