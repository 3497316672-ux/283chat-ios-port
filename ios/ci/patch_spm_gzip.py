from pathlib import Path

p = Path("ios/App/CapApp-SPM/Package.swift")
s = p.read_text(encoding="utf-8")
if "GzipSwift" not in s:
    dep_start = s.index("    dependencies: [")
    dep_end = s.index("\n    ],", dep_start)
    s = s[:dep_end] + ',\n        .package(name: "Gzip", url: "https://github.com/1024jp/GzipSwift.git", exact: "5.2.0")' + s[dep_end:]
    old_prod = '.product(name: "Capacitor", package: "capacitor-ios")'
    assert s.count(old_prod) == 1, "Capacitor SPM product anchor not found"
    new_prod = old_prod + ',\n                .product(name: "Gzip", package: "Gzip")'
    s = s.replace(old_prod, new_prod, 1)
    p.write_text(s, encoding="utf-8")
    print("Injected GzipSwift 5.2.0 into CapApp-SPM Package.swift")
else:
    print("GzipSwift already present")
