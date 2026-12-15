class HongguoChapter {
  final String imageKey;
  final List<HongguoPage> pages;

  HongguoChapter._(this.imageKey, this.pages);

  factory HongguoChapter.fromJson(Map<String, dynamic> json, String chapterId) {
    final key = json['encrypt_key'];
    final images = json['picInfos'];
    if (json['itemId'].toString() != chapterId ||
        json['encrypt'] != true ||
        key is! String ||
        !RegExp(
          r'^(?:[0-9a-fA-F]{32}|[0-9a-fA-F]{48}|[0-9a-fA-F]{64})$',
        ).hasMatch(key) ||
        images is! List ||
        images.isEmpty ||
        images.length > 2000) {
      throw const FormatException('Invalid chapter metadata');
    }
    return HongguoChapter._(
      key,
      List.unmodifiable(
        images.map((image) {
          if (image is! Map) {
            throw const FormatException('Invalid image metadata');
          }
          return HongguoPage.fromJson(image);
        }),
      ),
    );
  }
}

class HongguoPage {
  static const _allowedHosts = {
    'p3-reading-sign.fqnovelpic.com',
    'p3-novel1-sign.byteimg.com',
    'p6-novel1-sign.byteimg.com',
    'p9-novel1-sign.byteimg.com',
  };

  final Uri url;
  final int width;
  final int height;

  HongguoPage._(this.url, this.width, this.height);

  factory HongguoPage.fromJson(Map<dynamic, dynamic> json) {
    final value = json['picUrl'];
    final width = json['width'];
    final height = json['height'];
    final uri = value is String ? Uri.tryParse(value) : null;
    if (uri == null ||
        uri.scheme != 'https' ||
        !_allowedHosts.contains(uri.host) ||
        uri.hasPort ||
        uri.userInfo.isNotEmpty ||
        uri.hasFragment ||
        width is! int ||
        height is! int ||
        width <= 0 ||
        height <= 0 ||
        width * height > 16000000) {
      throw const FormatException('Invalid image metadata');
    }
    return HongguoPage._(uri, width, height);
  }
}
