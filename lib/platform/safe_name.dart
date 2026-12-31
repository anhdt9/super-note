/// Tên trên Drive có thể chứa ký tự mà hệ điều hành cấm, hoặc cả đường dẫn.
String safeFileName(String name) {
  var safe = name
      .replaceAll(RegExp(r'[<>:"/\\|?*\x00-\x1f]'), '_')
      .replaceAll(RegExp(r'[. ]+$'), '')
      .trim();
  if (RegExp(r'^(con|prn|aux|nul|com\d|lpt\d)(\.|$)', caseSensitive: false)
      .hasMatch(safe)) {
    safe = '_$safe';
  }
  if (safe.length > 150) {
    final dot = safe.lastIndexOf('.');
    final ext = dot > 0 && safe.length - dot <= 12 ? safe.substring(dot) : '';
    safe = safe.substring(0, 150 - ext.length) + ext;
  }
  return safe.isEmpty ? 'tep' : safe;
}
