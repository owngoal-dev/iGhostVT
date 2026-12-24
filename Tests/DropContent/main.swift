// What a drop is taken for, from the types real apps register, and how its path reaches the shell.
import Foundation
import UniformTypeIdentifiers

var failures = 0

func check(_ condition: Bool, _ message: String) {
    print("  \(condition ? "ok  " : "FAIL") \(message)")
    if !condition {
        failures += 1
    }
}

func content(_ types: [String], named name: String? = nil) -> DropContent? {
    DropContent(typeIdentifiers: types, suggestedName: name)
}

func file(_ types: [String], named name: String? = nil) -> String? {
    content(types, named: name)?.fileType?.identifier
}

print("files")
check(file(["net.daringfireball.markdown", "public.file-url"], named: "notes.md") == "net.daringfireball.markdown", "a text file is a file")
check(file(["public.shell-script"], named: "run") == "public.shell-script", "a script without an extension is a file")
check(file(["public.heic", "public.jpeg"], named: "IMG_1") == "public.heic", "a photo is an image")
check(file(["public.png"]) == "public.png", "so is one without a name")
check(file(["com.compuserve.gif"], named: "a.gif") == "com.compuserve.gif", "a GIF stays a GIF")
check(file(["com.apple.flat-rtfd", "public.file-url"], named: "a.rtfd") == "com.apple.flat-rtfd", "an rtfd file is a file")
check(file(["public.zip-archive"], named: "a.zip") == "public.zip-archive", "an archive is a file")
let folder = content(["dyn.ah62d4rv4ge8", "public.file-url", "public.url"], named: "folder")
check(folder?.hasFileURL == true && folder?.fileType == nil, "a folder goes by its URL")

print("text and links")
let selection = content(["com.apple.webarchive", "public.html", "public.utf8-plain-text"])
check(selection?.isText == true && selection?.fileType == nil, "text selected in a page is text")
let note = content(["com.apple.flat-rtfd", "public.rtf", "public.utf8-plain-text"], named: "A note")
check(note?.isText == true && note?.fileType == nil, "a note's text is text, though it has a name")
let plain = content(["public.utf8-plain-text"])
check(plain?.isText == true && plain?.fileType == nil, "plain text is text")
let link = content(["public.url", "public.utf8-plain-text"], named: "A page's title")
check(link?.isLink == true && link?.fileType == nil, "a link with its page's title is a link")
check(content([]) == nil && content(["dyn.ah62d4rv4ge8"]) == nil, "nothing known is refused")

print("escaping")
check(DropContent.shellEscaped("/tmp/a b;c") == "/tmp/a\\ b\\;c", "what the shell reads is escaped")
let marked = DropContent.shellEscaped("/tmp/a;\u{301}rm\u{20}\u{308}x")
check(marked.unicodeScalars.elementsEqual("/tmp/a\\;\u{301}rm\\ \u{308}x".unicodeScalars), "also under a combining mark")
check(DropContent.shellEscaped("/tmp/文件-é.txt") == "/tmp/文件-é.txt", "the rest is left alone")

print(failures == 0 ? "drop-content: all passed" : "drop-content: \(failures) failed")
exit(failures == 0 ? 0 : 1)
