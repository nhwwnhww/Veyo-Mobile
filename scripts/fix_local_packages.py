#!/usr/bin/env python3
"""
Removes redundant legacy `Packages/*` folder PBXFileReference / PBXGroup entries generated
alongside `XCLocalSwiftPackageReference` by XcodeGen, and ensures each
`XCSwiftPackageProductDependency` links back to its `XCLocalSwiftPackageReference`.
Idempotent postGenCommand helper for `project.yml`.
"""

from pathlib import Path
import re
import sys


def main() -> int:
    pbxproj_path = Path("VeyoMobile.xcodeproj/project.pbxproj")
    if not pbxproj_path.exists():
        print(f"Skipping: {pbxproj_path} not found", file=sys.stderr)
        return 0

    text = pbxproj_path.read_text(encoding="utf-8")

    # 1. Map local package name -> XCLocalSwiftPackageReference UUID
    local_ref_pattern = re.compile(
        r'([0-9A-F]{24})\s*/\*\s*XCLocalSwiftPackageReference "([^"]+)"\s*\*/\s*=\s*\{\s*'
        r'isa = XCLocalSwiftPackageReference;\s*'
        r'relativePath = ([^;]+);\s*'
        r'\};',
        re.MULTILINE,
    )
    local_refs: dict[str, tuple[str, str]] = {}
    for match in local_ref_pattern.finditer(text):
        uuid, label, rel_path = match.group(1), match.group(2), match.group(3).strip().strip('"')
        pkg_name = Path(rel_path).name
        local_refs[pkg_name] = (uuid, label)

    if not local_refs:
        return 0

    # 2. Remove legacy folder PBXFileReference entries pointing at `Packages/<Name>`
    removed_file_refs: set[str] = set()
    folder_ref_pattern = re.compile(
        r'^\s*([0-9A-F]{24})\s*/\*\s*[^*]+\*/\s*=\s*\{isa = PBXFileReference;\s*'
        r'lastKnownFileType = folder;\s*name = ([^;]+);\s*path = (Packages/[^;]+);\s*sourceTree = SOURCE_ROOT;\s*\};\n',
        re.MULTILINE,
    )

    def strip_folder_ref(match: re.Match[str]) -> str:
        uuid = match.group(1)
        name = match.group(2).strip().strip('"')
        if name in local_refs:
            removed_file_refs.add(uuid)
            return ""
        return match.group(0)

    text = folder_ref_pattern.sub(strip_folder_ref, text)

    # 3. Remove the redundant `Packages` PBXGroup if all of its children were removed
    packages_group_pattern = re.compile(
        r'^\s*([0-9A-F]{24})\s*/\*\s*Packages\s*\*/\s*=\s*\{\s*'
        r'isa = PBXGroup;\s*'
        r'children = \(\s*((?:[0-9A-F]{24}\s*/\*[^*]+\*/,\s*)*)\);\s*'
        r'path = Packages;\s*'
        r'sourceTree = "<group>";\s*'
        r'\};\n',
        re.MULTILINE,
    )
    removed_group_uuids: set[str] = set()

    def strip_packages_group(match: re.Match[str]) -> str:
        group_uuid = match.group(1)
        children_block = match.group(2)
        child_uuids = re.findall(r'([0-9A-F]{24})', children_block)
        if child_uuids and all(u in removed_file_refs for u in child_uuids):
            removed_group_uuids.add(group_uuid)
            return ""
        return match.group(0)

    text = packages_group_pattern.sub(strip_packages_group, text)

    # Remove dangling references to removed groups / folder refs from parent children lists
    for uuid in removed_group_uuids | removed_file_refs:
        text = re.sub(rf'^\s*{uuid}\s*/\*[^*]*\*/,\n', '', text, flags=re.MULTILINE)

    # 4. Ensure each XCSwiftPackageProductDependency links to its XCLocalSwiftPackageReference
    dep_pattern = re.compile(
        r'([0-9A-F]{24}\s*/\*[^*]+\*/\s*=\s*\{\s*'
        r'isa = XCSwiftPackageProductDependency;\s*)'
        r'(?!package = )'
        r'(productName = ([^;]+);\s*'
        r'\};)',
        re.MULTILINE,
    )

    def add_package_backlink(match: re.Match[str]) -> str:
        prefix, suffix, product_name = match.group(1), match.group(2), match.group(3).strip().strip('"')
        if product_name in local_refs:
            pkg_uuid, label = local_refs[product_name]
            return f'{prefix}package = {pkg_uuid} /* XCLocalSwiftPackageReference "{label}" */;\n\t\t\t{suffix}'
        return match.group(0)

    text = dep_pattern.sub(add_package_backlink, text)

    pbxproj_path.write_text(text, encoding="utf-8")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
