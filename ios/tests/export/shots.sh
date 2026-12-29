#!/bin/bash
# Throwaway: pictures of the Watch faces page in the simulator, with made-up data.
out=/tmp/shots; rm -rf $out; mkdir -p $out
cd ../../..
command -v xcodegen > /dev/null || brew install -q xcodegen
rm -rf /tmp/shotapp && cp -R . /tmp/shotapp && cd /tmp/shotapp
sed -i.bak 's/Band(name: "Xiaomi Smart Band 10 Pro", mac/Band(name: "Xiaomi Smart Band 9 C3D4", mac/' ios/Freeband/App/DemoData.swift
python3 - <<'P'
def add(p, t):
    s=open(p).read(); open(p,'w').write(s+t)
add('ios/Freeband/App/AppModel+WatchFaces.swift', '''
extension AppModel {
    /// Throwaway, for pictures: a state the demo never stays in.
    static func picture(_ list: WatchFaceList) {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-shot"), i + 1 < args.count else { return }
        let faces = MiWatchFaces.demoFaces
        switch args[i + 1] {
        case "progress": list.begin(install: .init(name: "Night sky", percent: 40))
        case "settling": list.begin(install: .init(name: "Night sky", percent: 100, isSettling: true))
        case "there": list.show(faces, after: .stopped(.declined(2))); list.end(text(.stopped(.declined(2)), "Night sky", lost: nil))
        case "lost": list.show(faces, after: .stopped(.interrupted(.uploading))); list.end(text(.stopped(.interrupted(.uploading)), "Night sky", lost: BandLink.LinkError.disconnected.message))
        case "screen": list.refuse(WatchFaceFile.Problem.otherScreen(width: 336, height: 480).message)
        default: break
        }
    }
    static func pictureFile(preview: Bool) -> WatchFaceFile {
        var d = [UInt8](repeating: 0, count: 0x100)
        d.replaceSubrange(0..<4, with: [0x5A, 0xA5, 0x34, 0x12])
        d.replaceSubrange(0x28..<0x31, with: Array("987654321".utf8))
        d.replaceSubrange(0x68..<0x71, with: Array("Night sky".utf8))
        if preview {
            d.replaceSubrange(0x20..<0x24, with: [0, 1, 0, 0])
            d += [0, 0, 0, 0, 134, 0, 86, 1, 0, 0, 0, 0]
        }
        d += [UInt8](repeating: 7, count: 735_000)
        return try! WatchFaceFile(Data(d))
    }
}
''')
p='ios/Freeband/UI/Band/WatchFacesView.swift'
s=open(p).read()
a='        .fbScreen()\n'
assert s.count(a)==1
s=s.replace(a, '        .defaultScrollAnchor(ProcessInfo.processInfo.arguments.contains("bottom") ? .bottom : .top)\n'+a+'''        .task {
            try? await Task.sleep(for: .seconds(1))
            AppModel.picture(list)
            let args = ProcessInfo.processInfo.arguments
            if args.contains("ask") || args.contains("ask-blind") {
                picked = AppModel.pictureFile(preview: args.contains("ask"))
                isConfirming = true
            }
        }
''')
open(p,'w').write(s)
P
cd ios && xcodegen generate > /dev/null || exit 1
dev=$(xcrun simctl list devices available -j | python3 -c "
import json,sys
d=json.load(sys.stdin)['devices']
r=sorted(k for k in d if 'iOS' in k and any('iPhone' in x['name'] for x in d[k]))[-1]
print([x['udid'] for x in d[r] if 'iPhone' in x['name']][0])")
xcodebuild -project Freeband.xcodeproj -scheme Freeband -destination id=$dev -derivedDataPath /tmp/shotdd ONLY_ACTIVE_ARCH=YES CODE_SIGNING_ALLOWED=NO build > $out/build.txt 2>&1 || { grep -E "error:" $out/build.txt | sort -u | head -20; exit 1; }
xcrun simctl boot $dev; xcrun simctl bootstatus $dev > /dev/null
app=$(find /tmp/shotdd/Build/Products -maxdepth 2 -name Freeband.app | head -1)
id=$(plutil -extract CFBundleIdentifier raw $app/Info.plist)
xcrun simctl install $dev $app
shot() { # name, appearance, text size, then launch arguments
  name=$1; xcrun simctl ui $dev appearance $2; xcrun simctl ui $dev content_size $3; shift 3
  xcrun simctl terminate $dev $id > /dev/null 2>&1
  xcrun simctl launch $dev $id -freeband-demo full -onboarded YES -freeband-screen watch-faces "$@" > /dev/null
  sleep 9; xcrun simctl io $dev screenshot $out/$name.png > /dev/null 2>&1; sips -Z 1300 $out/$name.png > /dev/null
}
en="-AppleLanguages (en) -AppleLocale en_US"; tr="-AppleLanguages (tr) -AppleLocale tr_TR"
shot 01-list dark large $en
shot 02-ask dark large $en ask
shot 03-ask-blind light large $en ask-blind
shot 04-progress dark large $en -shot progress
shot 05-settling light large $en -shot settling
shot 06-there dark large $en -shot there
shot 07-lost light large $en -shot lost
shot 08-screen dark large $en -shot screen
shot 09-list-turkish light large $tr bottom
shot 10-ask-turkish dark large $tr ask
shot 11-screen-turkish dark large $tr -shot screen
shot 12-there-big-text dark accessibility-large $en -shot there
shot 13-progress-big-text-turkish light accessibility-large $tr -shot progress
shot 14-list-big-text light accessibility-large $en bottom
shot 15-ask-big-text dark accessibility-large $tr ask
python3 - <<'P'
import base64,glob,os
d=(os.environ.get('BITRISE_HTML_REPORT_DIR') or '/tmp/shots/report')+'/faces'
os.makedirs(d, exist_ok=True)
with open(d+'/index.html','w') as f:
    f.write('<!doctype html><meta charset="utf-8"><title>Watch faces page</title><body style="background:#777;display:flex;flex-wrap:wrap;gap:12px">')
    for p in sorted(glob.glob('/tmp/shots/*.png')):
        f.write('<figure style="margin:0"><figcaption>%s</figcaption><img width="300" src="data:image/png;base64,%s"></figure>'%(os.path.basename(p), base64.b64encode(open(p,'rb').read()).decode()))
print(len(glob.glob('/tmp/shots/*.png')), 'pictures')
P
