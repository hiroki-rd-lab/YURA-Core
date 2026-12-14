export const memoryCategories = {
  identity: '原則・アイデンティティ',
  profile: 'プロフィール',
  semantic: '事実・知識',
  episodic: '出来事',
  project: 'プロジェクト',
  procedural: '手順・好み',
  working: '作業メモ',
};

export const transferKinds = { extended: '詳細な人格設定', example: '対話例' };

const evidenceLabels = {
  userStatement: '本人の発言',
  analysis: 'AIによる分析',
  documentedSummary: '資料に記載された要約',
  normative: '方針・行動原則',
  example: '調整用の対話例',
};

export function categoryLabel(category, copy) {
  return copy?.memoryLabels?.categories?.[category] ?? memoryCategories[category] ?? category;
}

export function transferKindLabel(kind, copy) {
  return copy?.memoryLabels?.transferKinds?.[kind] ?? transferKinds[kind];
}

export function evidenceLabel(evidence, copy) {
  return copy?.memoryLabels?.evidence?.[evidence] ?? evidenceLabels[evidence] ?? (copy?.memoryLabels?.evidenceFallback || '出典区分未設定');
}

export function confidenceLabel(value, copy) {
  return typeof value === 'number' && Number.isFinite(value) ? `${Math.round(value * 100)}%` : (copy?.memoryLabels?.unset || '未設定');
}
