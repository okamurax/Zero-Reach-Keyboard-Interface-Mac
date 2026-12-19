// コピー・移動の中身 (DownloadsShelf の左のファイラーの「コピー」「移動」)。画面に依存しないので tests/ から直接呼ぶ。
//
// ファイルを失わないための決まり:
// - 上書きは絶対にしない。コピーは FileManager の copyItem (移し先に同名があると何もせず失敗する)。
//   同じボリュームの移動は renamex_np の RENAME_EXCL (同名があれば OS が置き換えずに失敗させる)。
//   FileManager の moveItem は「調べてから rename(2)」で、その間にできた同名を rename(2) が置き換えて消すので使わない
// - 同名の有無はリンク先をたどらずに調べる (移し先に壊れたシンボリックリンクがあっても同名として扱う)
// - 同名がある時は、呼ぶ側が keepBoth を指定した場合だけ「名前 2.拡張子」「名前 3.拡張子」… の空いている名前で置く
//   (Finder の「両方とも残す」と同じ付け方)。指定が無ければその 1 つは飛ばす
// - 移動は同じボリュームなら名前の付け替え 1 回 (元が消えて先に現れる)。別ボリュームならコピーしてから元を消す。
//   元に消せない物があれば始めない。それでも消す途中で失敗した時だけ .partial (移し先は揃っている)。
//   RENAME_EXCL に対応しないボリューム (exFAT など) だけは従来どおり moveItem に任せる
// - コピーが途中で失敗したら、途中までできた分を消す (失敗した時は移し先に何も残さない)
// - 元と同じフォルダへの移動は何もしない。フォルダを自分自身の中へコピー・移動するのは断る (コピーが終わらなくなる)

import Foundation

enum TransferOutcome: Equatable {
    case done(URL)          // 置いた。置いた場所
    case skipped(String)    // 何もしていない (理由)
    case failed(String)     // できなかった。元はそのまま・移し先に残骸なし (理由)
    case partial(String)    // 別ボリュームへの移動で、移し先へのコピーは済んだが元の一部を消せなかった (理由)
}

// 移し先のフォルダに、同じ名前 (APFS が同じとみなす名前を含む) が既にあるか
func transferConflicts(_ src: URL, into dir: URL) -> Bool {
    itemExists(dir.appendingPathComponent(src.lastPathComponent))
}

// リンク先をたどらずに、その名前の物があるか (fileExists は壊れたリンクを「無い」と答える)
private func itemExists(_ url: URL) -> Bool {
    var st = stat()
    return lstat(url.path, &st) == 0
}

private struct NameTaken: Error {}
private struct Refused: Error { let reason: String }       // 何もせずに断った → .failed
private struct PartlyMoved: Error { let reason: String }   // コピーは済んだが元の一部が残った → .partial

// コピー。同名があれば (copyItem が) 何もせずに失敗する。それ以外の理由で途中で失敗したら、
// 途中までできた分を消して移し先を元に戻す (同名があれば始まらないので、そこにある物は自分が作った物)
private func copyFresh(_ src: URL, to dst: URL) throws {
    do {
        try FileManager.default.copyItem(at: src, to: dst)
    } catch let error as CocoaError where error.code == .fileWriteFileExists {
        throw error
    } catch {
        if itemExists(dst) { try? FileManager.default.removeItem(at: dst) }
        throw error
    }
}

// 元を消せない物 (書き込めないフォルダの中身・ロックされた物) があれば、その名前。別ボリュームへの移動で、
// コピーしてから元を消す途中で止まらないよう、始める前に確かめる
private func firstUndeletable(_ src: URL) -> String? {
    let locked = UInt32(UF_IMMUTABLE | UF_APPEND | SF_IMMUTABLE | SF_APPEND)
    // path を消せるか (入っているフォルダに書き込めて、本人がロックされていない)。フォルダなら中身も消せるか
    func blocker(_ path: String) -> String? {
        var st = stat()
        guard lstat(path, &st) == 0 else { return path }
        if st.st_flags & locked != 0 { return path }
        if st.st_mode & S_IFMT == S_IFDIR && access(path, W_OK | X_OK) != 0 { return path }
        return nil
    }
    let parent = src.deletingLastPathComponent().path
    if access(parent, W_OK | X_OK) != 0 { return parent }
    if let b = blocker(src.path) { return b }
    if let items = FileManager.default.enumerator(atPath: src.path) {
        for case let rel as String in items {
            if let b = blocker(src.appendingPathComponent(rel).path) { return b }
        }
    }
    return nil
}

// 移動の本体。同名があれば NameTaken を投げ、決して上書きしない
private func moveExclusive(_ src: URL, to dst: URL) throws {
    if renamex_np(src.path, dst.path, UInt32(RENAME_EXCL)) == 0 { return }
    let err = errno
    switch err {
    case EEXIST:
        throw NameTaken()
    case EXDEV:
        // 別ボリューム: コピーしてから元を消す。消せない物があれば始めない (途中で止まって両方に残るのを避ける)
        if let b = firstUndeletable(src) {
            throw Refused(reason: "「\((b as NSString).lastPathComponent)」を消せない (書き込めないフォルダかロックされている) ので移動しません。")
        }
        try copyFresh(src, to: dst)
        do {
            try FileManager.default.removeItem(at: src)
        } catch {
            throw PartlyMoved(reason: "移し先にはコピーしましたが、元の一部を消せずに残しています (\((error as NSError).localizedDescription))")
        }
    case ENOTSUP:
        // RENAME_EXCL に対応しないボリューム。調べてから移すまでの間の上書きの隙は残る (従来どおり)
        try FileManager.default.moveItem(at: src, to: dst)
    default:
        throw NSError(domain: NSPOSIXErrorDomain, code: Int(err))
    }
}

func transferItem(_ src: URL, into dir: URL, move: Bool, keepBoth: Bool) -> TransferOutcome {
    // 送る元そのものがリンクなら、リンクとして扱う (たどるのは入っているフォルダの側だけ。
    // 元までたどると、リンク先のフォルダへの移動を「既にある」、リンク先の下へのコピーを「自分の中」と誤って断る)。
    // リンクでなければ全部たどる。たどると名前の大文字小文字・濁点の合成/分解もディスク上の書き方に揃い、比べられる
    let srcStd = src.standardizedFileURL
    var st = stat()
    let srcIsLink = lstat(srcStd.path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFLNK
    let srcPath = srcIsLink
        ? srcStd.deletingLastPathComponent().resolvingSymlinksInPath().appendingPathComponent(srcStd.lastPathComponent).path
        : srcStd.resolvingSymlinksInPath().path
    let dirPath = dir.standardizedFileURL.resolvingSymlinksInPath().path
    if dirPath == srcPath || dirPath.hasPrefix(srcPath + "/") {
        return .failed("フォルダをそれ自身の中へは\(move ? "移動" : "コピー")できません。")
    }
    if move && (srcPath as NSString).deletingLastPathComponent == dirPath {
        return .skipped("既にこのフォルダにあります。")
    }
    let name = src.lastPathComponent
    // 同名が無ければ元の名前で。あれば keepBoth の時だけ番号を付けた名前を順に試す
    // (試す直前に調べるが、調べてから置くまでに同名ができても copyItem / moveItem が失敗するだけで上書きはしない)
    var candidate = dir.appendingPathComponent(name)
    var number = 1
    while true {
        if !itemExists(candidate) {
            do {
                if move { try moveExclusive(src, to: candidate) } else { try copyFresh(src, to: candidate) }
                return .done(candidate)
            } catch is NameTaken {
                // 調べた後に同名ができた。下の番号付けへ
            } catch let error as CocoaError where error.code == .fileWriteFileExists {
                // 同上 (コピー)
            } catch let e as Refused {
                return .failed(e.reason)
            } catch let e as PartlyMoved {
                return .partial(e.reason)
            } catch {
                return .failed((error as NSError).localizedDescription)
            }
        }
        // 同名がある。keepBoth の時だけ次の番号へ進める (必ず名前が変わるので、同じ名前を試し続けることはない)
        guard keepBoth else { return .skipped("同じ名前のものが既にあります。") }
        number += 1
        if number > 9999 { return .failed("空いている名前が見つかりません。") }
        candidate = dir.appendingPathComponent(numberedName(name, number))
    }
}

// "写真.jpg" → "写真 2.jpg"、"フォルダ" → "フォルダ 2"、".tar.gz" のような二重拡張子は最後の拡張子だけ残す
func numberedName(_ name: String, _ n: Int) -> String {
    let ext = (name as NSString).pathExtension
    let base = (name as NSString).deletingPathExtension
    if ext.isEmpty || base.isEmpty { return "\(name) \(n)" }
    return "\(base) \(n).\(ext)"
}
