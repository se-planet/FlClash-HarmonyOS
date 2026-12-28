// Preserve every character, including newlines, but keep very large notices
// out of a single text layout. Prefer a line break and never split a surrogate.
export function noticePages(content: string): string[] {
  const pages: string[] = []
  let offset = 0
  while (content.length - offset > 6000) {
    let end = offset + 6000
    const next = content.lastIndexOf('\n', end - 1) + 1
    if (next > offset + 3000) end = next
    else if (content.charCodeAt(end) >= 0xdc00 && content.charCodeAt(end) <= 0xdfff) end--
    pages.push(content.slice(offset, end))
    offset = end
  }
  pages.push(content.slice(offset))
  return pages
}

export class NoticeDocument {
  title: string
  file: string
  constructor(title: string, file: string) {
    this.title = title
    this.file = file
  }
}

export function noticeDocuments(candidate: boolean): NoticeDocument[] {
  const docs = [
    new NoticeDocument('软件许可 · GPL v3', 'LICENSE'),
    new NoticeDocument('移植与致谢', 'HARMONY_NOTICES.md'),
    new NoticeDocument('图标来源', 'ICON_NOTICES.txt'),
    new NoticeDocument('内核组件', 'THIRD_PARTY_NOTICES.md'),
    new NoticeDocument('依赖许可', 'RUST_NOTICES.txt')
  ]
  if (candidate) {
    docs.push(new NoticeDocument('候选内核说明', 'CANDIDATE_HARMONY_NOTICES.md'))
    docs.push(new NoticeDocument('候选内核组件', 'CANDIDATE_THIRD_PARTY_NOTICES.md'))
    docs.push(new NoticeDocument('候选内核依赖', 'CANDIDATE_RUST_NOTICES.txt'))
  }
  return docs
}
