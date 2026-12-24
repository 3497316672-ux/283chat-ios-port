from pathlib import Path

p = Path("ios/App/CapApp-SPM/Package.swift")
s = p.read_text(encoding="utf-8")
if "GzipSwift" not in s:
    old_dep = '        .package(name: "capacitor-ios", path: "../../../node_modules/@capacitor/ios")'
    new_dep = old_dep + ',\n        .package(name: "Gzip", url: "https://github.com/1024jp/GzipSwift.git", exact: "5.2.0")'
    assert s.count(old_dep) == 1, "Capacitor SPM dependency anchor not found"
    s = s.replace(old_dep, new_dep, 1)
    old_prod = '                .product(name: "Capacitor", package: "capacitor-ios")'
    new_prod = old_prod + ',\n                .product(name: "Gzip", package: "Gzip")'
    assert s.count(old_prod) == 1, "Capacitor SPM product anchor not found"
    s = s.replace(old_prod, new_prod, 1)
    p.write_text(s, encoding="utf-8")
    print("Injected GzipSwift 5.2.0 into CapApp-SPM Package.swift")
else:
    print("GzipSwift already present")
