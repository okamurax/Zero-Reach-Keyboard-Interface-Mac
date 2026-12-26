// DragTray の画面に依存しない判断。検査は tests/drag_tray_test.swift
import AppKit

// 見出しと行をつかんだ時に、送り先へ許す操作。左でつかめばコピーだけ、右でつかめば移動だけ。
// 両方を許すと、同じディスクかどうかで送り先がどちらかを選び、落とすまで分からない
func trayDragMask(rightButton: Bool) -> NSDragOperation { rightButton ? .move : .copy }

// 元の場所から無くなった物 (コピーした後で移動した・消した) を除く。
// 「無い」と確かに分かった時だけ除く (読む許可が無い・ディスクの応答が無いなどでは残す)
func trayPruned(_ urls: [URL]) -> [URL] {
    urls.filter {
        var st = stat()
        return lstat($0.path, &st) == 0 || !(errno == ENOENT || errno == ENOTDIR)
    }
}

// 渡す物と、送り先へ許す操作。ショートカットは、ここでエイリアスを作って、それをコピーさせる
// (元のファイルを「リンクだけ許す」で渡しても、Finder はエイリアスを作らない)。
// エイリアスは dir の中に置き、片付けない (送り先がいつ写し終えるか分からない。一時フォルダなので macOS が消す)
func trayPayload(_ urls: [URL], _ operation: NSDragOperation, dir: URL) throws -> ([URL], NSDragOperation) {
    guard operation == .link else { return (urls, operation) }
    let aliases = try urls.map { url -> URL in
        let data = try url.bookmarkData(options: .suitableForBookmarkFile)
        let folder = dir.appendingPathComponent(UUID().uuidString)   // 別の場所の同じ名前がぶつからないように 1 つずつ分ける
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let alias = folder.appendingPathComponent(url.lastPathComponent + "のエイリアス")   // Finder が作る時と同じ名前
        try URL.writeBookmarkData(data, to: alias)
        return alias
    }
    return (aliases, .copy)
}

// カーソルとの間の空き
let trayGap: CGFloat = 14

// 窓を置く場所 (左下の点)。カーソルの右下に出し、はみ出す時は左・上へ回す。カーソルには重ねない
func trayOrigin(cursor: CGPoint, size: CGSize, screen: CGRect) -> CGPoint {
    var p = CGPoint(x: cursor.x + trayGap, y: cursor.y - trayGap - size.height)
    if p.x + size.width > screen.maxX { p.x = cursor.x - trayGap - size.width }
    if p.y < screen.minY { p.y = cursor.y + trayGap }
    return p
}

// 見出しの文
func trayTitle(_ count: Int) -> String {
    count == 1 ? "1 個" : "\(count) 個まとめてドラッグ"
}
