// FortiVPNCore.swift の単体テスト。tests/run.sh から FortiVPNCore.swift と一緒にビルドして動かす
import Foundation

setvbuf(stdout, nil, _IOLBF, 0)
registerSiteTests()
registerValidationTests()
registerTunnelTests()
registerScriptTests()
exit(runAll())
