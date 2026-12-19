class StellarJobAgreement {
  const StellarJobAgreement._({
    required this.title,
    required this.completionCriteria,
    required this.dueDate,
    this.acceptanceRequired = false,
    this.acceptedAt,
  });

  factory StellarJobAgreement.create({
    required String title,
    required String completionCriteria,
    String? dueDate,
  }) {
    title = title.trim();
    completionCriteria = completionCriteria.trim();
    if (title.isEmpty ||
        title.length > 120 ||
        RegExp(r'[\r\n\x00]').hasMatch(title)) {
      throw const FormatException(
        'Enter a title of up to 120 characters on one line.',
      );
    }
    if (completionCriteria.isEmpty ||
        completionCriteria.length > 4000 ||
        completionCriteria.contains('\u0000')) {
      throw const FormatException(
        'Enter completion criteria of up to 4000 characters.',
      );
    }
    if (dueDate != null) {
      final parsed = DateTime.tryParse('${dueDate}T00:00:00Z');
      if (!RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(dueDate) ||
          parsed == null ||
          parsed.year < 1 ||
          parsed.toIso8601String().substring(0, 10) != dueDate) {
        throw const FormatException(
          'Enter a valid due date as YYYY-MM-DD in UTC.',
        );
      }
    }
    return StellarJobAgreement._(
      title: title,
      completionCriteria: completionCriteria,
      dueDate: dueDate,
    );
  }

  factory StellarJobAgreement.fromJson(Object? value) {
    if (value case {
      'version': 1,
      'title': final String title,
      'completionCriteria': final String criteria,
    }) {
      final dueDate = (value as Map)['dueDate'];
      if (dueDate == null || dueDate is String) {
        final agreement = StellarJobAgreement.create(
          title: title,
          completionCriteria: criteria,
          dueDate: dueDate as String?,
        );
        final acceptanceRequired = value['acceptanceRequired'] == true;
        final acceptedAt = value['acceptedAt'];
        if (acceptedAt == null || (acceptedAt is int && acceptedAt > 0)) {
          return StellarJobAgreement._(
            title: agreement.title,
            completionCriteria: agreement.completionCriteria,
            dueDate: agreement.dueDate,
            acceptanceRequired: acceptanceRequired,
            acceptedAt: acceptedAt as int?,
          );
        }
      }
    }
    throw const FormatException('The server returned an invalid agreement.');
  }

  int get version => 1;
  final String title;
  final String completionCriteria;
  final String? dueDate;
  final bool acceptanceRequired;
  final int? acceptedAt;

  Map<String, Object?> toJson() => {
    'version': version,
    'title': title,
    'completionCriteria': completionCriteria,
    'dueDate': dueDate,
  };
}
