enum IconType { simpleIcon, customIcon, websiteIcon }

class AllIconData {
  final String title;
  final IconType type;
  final String? color;
  final String? slug;

  AllIconData({
    required this.title,
    required this.type,
    required this.color,
    this.slug,
  });
}
