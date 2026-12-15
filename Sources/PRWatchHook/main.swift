import Foundation
import HookKit

let input = FileHandle.standardInput.readDataToEndOfFile()
if let out = HookHandler.handle(input, base: HookPaths.base, now: Date()) {
    FileHandle.standardOutput.write(out)
}
exit(0)
