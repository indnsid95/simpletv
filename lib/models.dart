class Genre {
  final String id;
  final String title;
  const Genre(this.id, this.title);
}

class Channel {
  final String id;
  final String name;
  final int number;
  final String cmd; // portal command or direct stream url
  final String genreId;
  final String logo;
  final bool direct; // true = cmd is already a playable url (M3U)

  const Channel({
    required this.id,
    required this.name,
    required this.number,
    required this.cmd,
    required this.genreId,
    this.logo = '',
    this.direct = false,
  });
}

class ChannelPage {
  final List<Channel> items;
  final int totalPages;
  const ChannelPage(this.items, this.totalPages);
}

class EpgItem {
  final String title;
  final DateTime? start;
  final DateTime? end;
  const EpgItem(this.title, this.start, this.end);
}

/// A movie or a TV show.
class VodItem {
  final String id;
  final String name;
  final String cmd;
  final String poster;
  final String year;
  final String description;
  final bool isSeries;
  final bool direct;

  const VodItem({
    required this.id,
    required this.name,
    required this.cmd,
    this.poster = '',
    this.year = '',
    this.description = '',
    this.isSeries = false,
    this.direct = false,
  });
}

class VodPage {
  final List<VodItem> items;
  final int totalPages;
  const VodPage(this.items, this.totalPages);
}

class Season {
  final String id;
  final String name;
  final String cmd;
  final List<int> episodes;
  const Season(this.id, this.name, this.cmd, this.episodes);
}
