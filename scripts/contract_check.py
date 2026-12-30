#!/usr/bin/env python3
"""계약 v1 검사 — 웹·iOS·관리자가 공유하는 데이터 모양이 contracts/v1/ 과 같은지 본다.

scripts/ci_check.py 가 6번째 검사로 부른다. 혼자 돌릴 때: python3 scripts/contract_check.py

세 방향에서 본다:
  기준 파일   contracts/v1/golden/ (2026-12-30 실제 배포본 사본 + 합성 트랙) 이 스키마를 지키는가
  생산 쪽     지금 초안(admin_data)으로 만든 팩·config 가 스키마를 지키는가 — 새 필드가 생기면 실패
  소비 쪽     iOS 가 디코딩하는 필드가 스키마에 있는가 — 앱이 없는 필드를 기대하면 실패

스키마는 JSON Schema(draft 2020-12)의 부분집합만 쓴다. 아래 SUPPORTED 밖의 키워드가 나오면 검사가
조용히 건너뛰지 않도록 오류로 처리한다(의존성 없이 CI·EC2 어디서나 돌게 하려고 직접 구현했다).
"""
import copy
import glob
import json
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.join(ROOT, "scripts"))
V1 = os.path.join(ROOT, "contracts", "v1")

SUPPORTED = {"$schema", "$id", "$comment", "$defs", "$ref", "title", "description", "type", "const",
             "enum", "properties", "required", "additionalProperties", "items", "prefixItems",
             "minItems", "maxItems", "minimum", "maximum", "minLength", "maxLength", "pattern", "anyOf"}

# iOS 가 디코딩은 하지만 v1 생산자가 내지 않는 필드 — 옛 팩 형식의 흔적. 옵셔널이라 해는 없다.
# v2 에서 정리할 목록(contracts/v1/README.md §4 "알려진 어긋남").
CONSUMER_ONLY = {"Course": {"peak", "surface"}}


# ── 검증기 ─────────────────────────────────────────────────────────────
def _type_ok(v, t):
    if t == "null":
        return v is None
    if t == "boolean":
        return isinstance(v, bool)
    if t == "integer":
        return isinstance(v, int) and not isinstance(v, bool)
    if t == "number":
        return isinstance(v, (int, float)) and not isinstance(v, bool)
    if t == "string":
        return isinstance(v, str)
    if t == "array":
        return isinstance(v, list)
    if t == "object":
        return isinstance(v, dict)
    raise ValueError(f"알 수 없는 type: {t}")


def validate(value, schema, root=None, path="$"):
    """오류 목록(문자열)을 돌려준다. 빈 목록 = 통과."""
    root = root or schema
    unknown = set(schema) - SUPPORTED
    if unknown:
        raise ValueError(f"{path}: 검증기가 모르는 키워드 {sorted(unknown)} — contract_check.py SUPPORTED 에 구현할 것")
    if "$ref" in schema:
        ref = schema["$ref"]
        if not ref.startswith("#/$defs/"):
            raise ValueError(f"{path}: 지원하지 않는 $ref {ref}")
        return validate(value, root["$defs"][ref[len("#/$defs/"):]], root, path)
    errs = []
    if "anyOf" in schema:
        if all(validate(value, s, root, path) for s in schema["anyOf"]):
            return [f"{path}: anyOf 어느 형태와도 맞지 않음 — {json.dumps(value, ensure_ascii=False)[:80]}"]
    if "type" in schema:
        ts = schema["type"] if isinstance(schema["type"], list) else [schema["type"]]
        if not any(_type_ok(value, t) for t in ts):
            return [f"{path}: 타입 {ts} 이어야 하는데 {json.dumps(value, ensure_ascii=False)[:60]}"]
    if "const" in schema and value != schema["const"]:
        errs.append(f"{path}: {schema['const']!r} 이어야 하는데 {value!r}")
    if "enum" in schema and value not in schema["enum"]:
        errs.append(f"{path}: {schema['enum']} 중 하나여야 하는데 {value!r}")
    if isinstance(value, (int, float)) and not isinstance(value, bool):
        if "minimum" in schema and value < schema["minimum"]:
            errs.append(f"{path}: {value} < 최소 {schema['minimum']}")
        if "maximum" in schema and value > schema["maximum"]:
            errs.append(f"{path}: {value} > 최대 {schema['maximum']}")
    if isinstance(value, str):
        if "minLength" in schema and len(value) < schema["minLength"]:
            errs.append(f"{path}: 길이 {len(value)} < {schema['minLength']}")
        if "maxLength" in schema and len(value) > schema["maxLength"]:
            errs.append(f"{path}: 길이 {len(value)} > {schema['maxLength']}")
        if "pattern" in schema and not re.search(schema["pattern"], value):
            errs.append(f"{path}: {value!r} 가 /{schema['pattern']}/ 와 맞지 않음")
    if isinstance(value, list):
        if "minItems" in schema and len(value) < schema["minItems"]:
            errs.append(f"{path}: 원소 {len(value)}개 < {schema['minItems']}")
        if "maxItems" in schema and len(value) > schema["maxItems"]:
            errs.append(f"{path}: 원소 {len(value)}개 > {schema['maxItems']}")
        pre = schema.get("prefixItems", [])
        for i, item in enumerate(value):
            sub = pre[i] if i < len(pre) else schema.get("items")
            if sub is not None:
                errs += validate(item, sub, root, f"{path}[{i}]")
    if isinstance(value, dict):
        for k in schema.get("required", []):
            if k not in value:
                errs.append(f"{path}: 필수 필드 {k!r} 없음")
        props = schema.get("properties", {})
        extra = schema.get("additionalProperties", True)
        for k, v in value.items():
            if k in props:
                errs += validate(v, props[k], root, f"{path}.{k}")
            elif extra is False:
                errs.append(f"{path}: 계약에 없는 필드 {k!r} — 계약을 바꾸려면 contracts/ 부터 고칠 것")
            elif isinstance(extra, dict):
                errs += validate(v, extra, root, f"{path}.{k}")
    return errs


def schema(name):
    with open(os.path.join(V1, "schemas", f"{name}.schema.json"), encoding="utf-8") as f:
        return json.load(f)


def load(path):
    with open(path, encoding="utf-8") as f:
        return json.load(f)


# ── Swift 소비 쪽 필드 추출 ─────────────────────────────────────────────
def swift_struct_fields(path, struct):
    """`struct NAME … { … }` 의 저장 프로퍼티(let) 이름. CodingKeys 가 있으면 그 case 들."""
    src = open(os.path.join(ROOT, path), encoding="utf-8").read()
    m = re.search(r"\bstruct\s+" + struct + r"\b[^{]*\{", src)
    if not m:
        raise RuntimeError(f"{path} 에서 struct {struct} 를 못 찾았다")
    i, depth = m.end() - 1, 0
    for j in range(i, len(src)):
        depth += {"{": 1, "}": -1}.get(src[j], 0)
        if depth == 0:
            break
    body = src[i + 1:j]
    ck = re.search(r"enum\s+CodingKeys[^{]*\{([^}]*)\}", body)
    if ck:
        return {n.strip() for line in re.findall(r"case\s+([^\n]+)", ck.group(1))
                for n in line.split("//")[0].split(",") if n.strip()}
    names, depth = set(), 0
    for line in body.splitlines():
        code = line.split("//")[0]
        if depth == 0:
            lm = re.match(r"\s*(?:@\w+\s+)*(?:private\s+|public\s+)?let\s+([\w\s,]+?)\s*:", code)
            if lm:
                names |= {n.strip() for n in lm.group(1).split(",")}
        depth += code.count("{") - code.count("}")
    return names


def _props(s, *path):
    for p in path:
        s = s["properties"][p] if p != "[]" else s["items"]
    return set(s["properties"])


# ── 검사 ───────────────────────────────────────────────────────────────
def run():
    errs = []

    def check(label, value, sch):
        for e in validate(value, sch):
            errs.append(f"{label}: {e}")

    S = {n: schema(n) for n in ("routes", "spots", "contours", "display", "curations", "catalog", "track")}
    G = os.path.join(V1, "golden")

    # 1) 기준 파일 ↔ 스키마
    n_golden = 0
    for d in sorted(glob.glob(os.path.join(G, "packs", "*"))):
        for kind in ("routes", "spots", "contours"):
            p = os.path.join(d, f"{kind}.geojson")
            if os.path.exists(p):
                check(os.path.relpath(p, ROOT), load(p), S[kind]); n_golden += 1
    for name, kind in (("curations", "curations"), ("spot-display", "display"), ("poi-display", "display")):
        check(f"golden/config/{name}.json", load(os.path.join(G, "config", f"{name}.json")), S[kind]); n_golden += 1
    check("golden/catalog.json", load(os.path.join(G, "catalog.json")), S["catalog"]); n_golden += 1
    for ex, tr in load(os.path.join(G, "tracks.json"))["examples"].items():
        check(f"golden/tracks.json {ex}", tr, S["track"]); n_golden += 1

    # 2) 생산 쪽 — 지금 초안으로 만든 팩, 저장소의 config
    import draft_store
    from admin_server import _norm_curations
    n_drafts = 0
    for p in sorted(glob.glob(os.path.join(ROOT, "admin_data", "*", "draft.json"))):
        code = os.path.basename(os.path.dirname(p))
        routes, spots = draft_store.to_pack(load(p))
        check(f"to_pack({code}) routes", routes, S["routes"])
        check(f"to_pack({code}) spots", spots, S["spots"])
        n_drafts += 1
    for name, kind in (("spot-display", "display"), ("poi-display", "display")):
        check(f"admin_data/{name}.json", load(os.path.join(ROOT, "admin_data", f"{name}.json")), S[kind])
    for label, path in (("admin_data/curations.json", os.path.join(ROOT, "admin_data", "curations.json")),
                        ("golden/config/curations.json", os.path.join(G, "config", "curations.json"))):
        doc = load(path)
        try:   # 서버 검증(항목 종류별 규칙)도 통과해야 하고, 정규화 결과도 스키마를 지켜야 한다
            check(f"{label} (서버 정규화 후)", _norm_curations(copy.deepcopy(doc["curations"])), S["curations"])
        except ValueError as e:
            errs.append(f"{label}: 서버 검증 실패 — {e}")
        check(label, doc, S["curations"])

    # 3) DB 컬럼 — schema.sql 이 고정본과 같은가
    frozen = load(os.path.join(G, "supabase-columns.json"))["tables"]
    sql = open(os.path.join(ROOT, "supabase", "schema.sql"), encoding="utf-8").read()
    live = {}
    for m in re.finditer(r"create table if not exists (\w+) \((.*?)\n\);", sql, re.S):
        live[m.group(1)] = [ln.split("--")[0].strip().split()[0] for ln in m.group(2).splitlines()
                            if ln.split("--")[0].strip()
                            and ln.split()[0].lower() not in ("primary", "unique", "constraint", "foreign", "check")]
    if live != frozen:
        for t in sorted(set(live) | set(frozen)):
            if live.get(t) != frozen.get(t):
                errs.append(f"supabase/schema.sql {t}: {live.get(t)} ≠ 계약 v1 {frozen.get(t)}")
    cat_props = set(S["catalog"]["items"]["properties"])
    if set(frozen["mountains"]) != cat_props:
        errs.append(f"catalog.schema.json 필드 {sorted(cat_props)} ≠ mountains 컬럼 {frozen['mountains']}")

    # 4) 소비 쪽 — iOS 가 기대하는 필드가 계약에 있는가
    consumers = [
        ("ios/HiHeight/Course.swift", "Course", _props(S["routes"], "features", "[]", "properties")),
        ("ios/HiHeight/Mountain.swift", "Mountain", cat_props),
        ("ios/HiHeight/Curation.swift", "Curation", _props(S["curations"], "curations", "[]")),
        ("ios/HiHeight/Curation.swift", "CurationItem", _props(S["curations"], "curations", "[]", "items", "[]")),
        ("ios/HiHeight/AuthStore.swift", "ClimbInsert", set(frozen["climb_records"])),
        ("ios/HiHeight/AuthStore.swift", "TrackJSON", set(S["track"]["properties"])),
        ("ios/HiHeight/AuthStore.swift", "DiagJSON", _props(S["track"], "meta")),
        ("ios/HiHeight/AuthStore.swift", "ElevStat", _props(S["track"], "elev")),
    ]
    for path, struct, allowed in consumers:
        fields = swift_struct_fields(path, struct)
        if not fields:
            errs.append(f"{path} {struct}: 필드를 하나도 못 읽었다 — 추출 규칙을 확인할 것")
        missing = fields - allowed - CONSUMER_ONLY.get(struct, set())
        if missing:
            errs.append(f"{path} {struct}: 계약에 없는 필드를 기대한다 {sorted(missing)}")
    sel = re.search(r'name:\s*"select",\s*value:\s*"([^"]+)"',
                    open(os.path.join(ROOT, "ios/HiHeight/CatalogStore.swift"), encoding="utf-8").read())
    if not sel or set(sel.group(1).split(",")) - cat_props:
        errs.append(f"ios/HiHeight/CatalogStore.swift 카탈로그 select 에 계약 밖 컬럼: "
                    f"{sorted(set(sel.group(1).split(',')) - cat_props) if sel else '(select 를 못 찾음)'}")

    # 웹 생산 쪽 — saveClimb 이 넣는 컬럼
    js = open(os.path.join(ROOT, "app.js"), encoding="utf-8").read()
    rec = re.search(r"const rec = \{(.*?)\n  \};", js, re.S)
    web_cols = set(re.findall(r"^\s{4}(\w+):", rec.group(1), re.M)) if rec else set()
    if not web_cols or web_cols - set(frozen["climb_records"]):
        errs.append(f"app.js saveClimb rec 에 climb_records 밖 컬럼: {sorted(web_cols - set(frozen['climb_records'])) or '(rec 를 못 찾음)'}")

    return errs, {"golden": n_golden, "drafts": n_drafts, "consumers": len(consumers) + 2}


if __name__ == "__main__":
    errors, n = run()
    for e in errors:
        print(" ·", e)
    print(f"{'❌' if errors else '✅'} 계약 v1 — 기준 파일 {n['golden']}개 · 초안 {n['drafts']}산 · 소비 쪽 {n['consumers']}곳")
    sys.exit(1 if errors else 0)
