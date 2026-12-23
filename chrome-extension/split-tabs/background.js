// 今のタブが分割中なら解除し、そうでなければ右隣のタブと分割表示にする。
// 右隣が無い・グループや固定の状態が違うなど Chrome が分割を断る場合は何もしない。

chrome.commands.onCommand.addListener(async (command) => {
    if (command !== "toggle-split") return;
    const [tab] = await chrome.tabs.query({ active: true, currentWindow: true });
    if (!tab) return;
    if (tab.splitViewId != null && tab.splitViewId !== -1) {
        // 押した直後に分割が解けていたなどで断られた時は何もしない
        try {
            await chrome.tabs.unsplit(tab.splitViewId);
        } catch {
            // 何もしない
        }
        return;
    }
    const [right] = await chrome.tabs.query({ windowId: tab.windowId, index: tab.index + 1 });
    if (!right) return;
    // 隣が別のグループ・ピン留め・既に分割中などで断られた時は何もしない (拒否を投げっぱなしにしない)
    try {
        await chrome.tabs.createSplit([tab.id, right.id]);
    } catch {
        // 何もしない
    }
});
