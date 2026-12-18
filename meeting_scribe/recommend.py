"""Auto-recommend a folder for an unfiled meeting.

Combines two layers:
  1. Fast deterministic multi-signal scoring (offline, zero latency):
     - Calendar event attendees (IDF-weighted so your own email never skews a folder),
       non-public attendee email domains, recurring event titles, and calendar name
       compared against previously filed meetings and folder names.
     - Direct folder name / mapped T3 Code project name mentions in the calendar event,
       meeting title, summary, or transcript.
     - Content and mentioned-people similarity (IDF-weighted tokens) against meetings
       already filed in each folder.
  2. LLM classification fallback (reuses the configured meeting-scribe LLM backend)
     when deterministic signals are not decisive on their own.
"""
from __future__ import annotations

import json
import math
import re
from collections import Counter, defaultdict
from dataclasses import dataclass
from pathlib import Path

from . import llm
from .config import Config

PUBLIC_EMAIL_DOMAINS = frozenset({
    "gmail.com", "googlemail.com", "icloud.com", "me.com", "mac.com",
    "yahoo.com", "outlook.com", "hotmail.com", "live.com", "proton.me",
    "protonmail.com", "fastmail.com", "aol.com", "msn.com",
})

STOPWORDS = frozenset({
    "about", "after", "again", "also", "and", "any", "are", "been", "before",
    "being", "between", "both", "but", "call", "can", "could", "date", "did",
    "does", "doing", "done", "during", "each", "for", "from", "get", "getting",
    "going", "good", "got", "had", "has", "have", "her", "here", "him", "his",
    "how", "into", "items", "just", "key", "know", "like", "make", "may",
    "meeting", "meetings", "more", "most", "much", "need", "needs", "new",
    "next", "not", "notes", "now", "off", "one", "only", "other", "our", "out",
    "over", "own", "people", "really", "right", "said", "same", "see", "she",
    "should", "some", "still", "such", "summary", "sync", "take", "takeaways",
    "talk", "team", "than", "that", "the", "their", "them", "then", "there",
    "these", "they", "thing", "things", "think", "this", "those", "through",
    "time", "today", "too", "two", "under", "until", "use", "very", "want",
    "was", "way", "week", "weekly", "well", "were", "what", "when", "where",
    "which", "while", "who", "will", "with", "work", "would", "year", "yes",
    "you", "your", "action", "decisions", "follow", "review", "update",
})

MIN_LLM_CONFIDENCE = 0.65


@dataclass
class Recommendation:
    folder_id: str
    folder_name: str
    confidence: float
    reason: str
    source: str  # "signals" | "llm"


def parse_calendar(raw: str | dict | None) -> dict:
    if isinstance(raw, dict):
        return raw
    if not raw or not isinstance(raw, str):
        return {}
    try:
        obj = json.loads(raw)
        return obj if isinstance(obj, dict) else {}
    except ValueError:
        return {}


def _tokens(text: str) -> set[str]:
    if not text:
        return set()
    words = re.findall(r"[a-z0-9][a-z0-9_-]{1,}", text.lower())
    return {w for w in words if len(w) >= 3 and w not in STOPWORDS and not w.isdigit()}


def _attendee_emails(cal: dict) -> dict[str, str]:
    """Return {lowercase_email: display_name} from a calendar event dict."""
    out: dict[str, str] = {}
    for att in cal.get("attendees") or []:
        if not isinstance(att, dict):
            continue
        email = (att.get("email") or "").strip().lower()
        name = (att.get("name") or "").strip()
        if email:
            out[email] = name or email.split("@")[0]
    return out


def _attendee_names(cal: dict) -> set[str]:
    out: set[str] = set()
    for att in cal.get("attendees") or []:
        if not isinstance(att, dict):
            continue
        name = (att.get("name") or "").strip().lower()
        if len(name) >= 3:
            out.add(name)
    return out


def _org_domains(emails: dict[str, str]) -> set[str]:
    domains: set[str] = set()
    for email in emails:
        if "@" in email:
            dom = email.rsplit("@", 1)[1].lower()
            if dom and dom not in PUBLIC_EMAIL_DOMAINS:
                domains.add(dom)
    return domains


def _folder_identity_terms(folder: dict) -> set[str]:
    terms: set[str] = set()
    name = (folder.get("name") or "").strip()
    if name:
        terms.add(name.lower())
        terms.update(_tokens(name))
    proj = (folder.get("t3_project") or "").strip()
    if proj and not proj.endswith("/.t3/scratch") and proj != "~/.t3/scratch":
        base = Path(proj).name.lower()
        if len(base) >= 3 and base not in STOPWORDS:
            terms.add(base)
            terms.update(_tokens(base.replace("-", " ").replace("_", " ")))
    return terms


def _norm_title(title: str) -> str:
    t = re.sub(r"^\d{4}-\d{2}-\d{2}\s+", "", (title or "").strip()).lower()
    return re.sub(r"[^a-z0-9]+", " ", t).strip()


def score_folders(
    meeting: dict,
    folders: list[dict],
    filed_meetings: list[dict],
    transcript: str | None = None,
) -> list[tuple[dict, float, list[str]]]:
    """Deterministically score each folder for `meeting` using calendar, history, and content."""
    if not folders:
        return []

    by_folder: dict[str, list[dict]] = defaultdict(list)
    for fm in filed_meetings:
        fid = fm.get("folder_id")
        if fid and fm.get("id") != meeting.get("id"):
            by_folder[fid].append(fm)

    # Build per-folder historical profiles + document-frequency counts for IDF weighting.
    n_folders = max(len(folders), 1)
    folder_emails: dict[str, Counter[str]] = {}
    folder_domains: dict[str, Counter[str]] = {}
    folder_cal_names: dict[str, Counter[str]] = {}
    folder_cal_titles: dict[str, set[str]] = {}
    folder_tokens: dict[str, Counter[str]] = {}

    df_email: Counter[str] = Counter()
    df_domain: Counter[str] = Counter()
    df_token: Counter[str] = Counter()

    for f in folders:
        fid = f["id"]
        emails_c: Counter[str] = Counter()
        domains_c: Counter[str] = Counter()
        cal_names_c: Counter[str] = Counter()
        cal_titles_s: set[str] = set()
        tokens_c: Counter[str] = Counter()

        for fm in by_folder.get(fid, []):
            cal = parse_calendar(fm.get("calendar_json"))
            em = _attendee_emails(cal)
            for e in em:
                emails_c[e] += 1
            for d in _org_domains(em):
                domains_c[d] += 1
            cn = (cal.get("calendar_name") or "").strip().lower()
            if cn:
                cal_names_c[cn] += 1
            ct = _norm_title(cal.get("title") or "")
            if len(ct) >= 4:
                cal_titles_s.add(ct)
            text_blob = " ".join(filter(None, [
                fm.get("title") or "",
                fm.get("summary_md") or "",
                cal.get("title") or "",
            ]))
            for tok in _tokens(text_blob):
                tokens_c[tok] += 1

        folder_emails[fid] = emails_c
        folder_domains[fid] = domains_c
        folder_cal_names[fid] = cal_names_c
        folder_cal_titles[fid] = cal_titles_s
        folder_tokens[fid] = tokens_c

        for e in emails_c:
            df_email[e] += 1
        for d in domains_c:
            df_domain[d] += 1
        for t in tokens_c:
            df_token[t] += 1

    # Extract target meeting signals.
    cal = parse_calendar(meeting.get("calendar_json"))
    m_emails = _attendee_emails(cal)
    m_domains = _org_domains(m_emails)
    m_cal_name = (cal.get("calendar_name") or "").strip().lower()
    m_cal_title = _norm_title(cal.get("title") or "")
    m_title = (meeting.get("title") or "").strip()
    m_summary = (meeting.get("summary_md") or "").strip()
    m_tx_head = (transcript or "")[:4000]
    m_text_lower = " ".join(filter(None, [cal.get("title") or "", m_cal_name, m_title, m_summary, m_tx_head])).lower()
    m_tokens = _tokens(" ".join(filter(None, [cal.get("title") or "", m_title, m_summary, m_tx_head])))

    scored: list[tuple[dict, float, list[str]]] = []
    for f in folders:
        fid = f["id"]
        score = 0.0
        reasons: list[str] = []

        # 1. Exact recurring calendar event title match
        if m_cal_title and m_cal_title in folder_cal_titles[fid]:
            score += 6.0
            reasons.append(f"Recurring calendar event “{cal.get('title', '').strip()}”")

        # 2. Attendee email overlap (IDF-weighted so user's own email present in every folder gets ~0 weight)
        matched_people: list[tuple[float, str]] = []
        for email, display in m_emails.items():
            cnt = folder_emails[fid].get(email, 0)
            if cnt <= 0:
                continue
            df = df_email[email]
            if n_folders > 1 and df >= n_folders:
                continue  # appears in every folder (likely the user themselves)
            idf = math.log((n_folders + 1) / (df + 0.5)) + 0.5
            weight = idf * min(2.2, 1.0 + 0.35 * (cnt - 1))
            score += weight * 1.8
            matched_people.append((weight, display))
        if matched_people:
            matched_people.sort(reverse=True)
            names = ", ".join(p for _, p in matched_people[:3])
            reasons.append(f"Recurring attendees ({names})")

        # 3. Work email domain overlap
        matched_domains: list[str] = []
        for dom in m_domains:
            if folder_domains[fid].get(dom, 0) > 0:
                df = df_domain[dom]
                if n_folders > 1 and df >= n_folders:
                    continue
                idf = math.log((n_folders + 1) / (df + 0.5)) + 0.5
                score += idf * 1.6
                matched_domains.append(dom)
        if matched_domains and not matched_people:
            reasons.append(f"Attendee domain @{matched_domains[0]}")

        # 4. Calendar name match against folder history or folder identity
        id_terms = _folder_identity_terms(f)
        if m_cal_name:
            if folder_cal_names[fid].get(m_cal_name, 0) > 0 and sum(
                1 for other in folder_cal_names.values() if other.get(m_cal_name, 0) > 0
            ) == 1:
                score += 2.2
                reasons.append(f"Calendar “{cal.get('calendar_name')}”")
            elif any(term in m_cal_name for term in id_terms if len(term) >= 3):
                score += 3.0
                reasons.append(f"Calendar “{cal.get('calendar_name')}” matches {f['name']}")

        # 5. Direct folder / T3 project name mention in title, calendar, or summary
        fname_lower = (f.get("name") or "").strip().lower()
        name_hit = False
        if len(fname_lower) >= 3 and re.search(rf"\b{re.escape(fname_lower)}\b", m_text_lower):
            name_hit = True
            # Weight higher when it appears in the meeting/calendar title vs body
            in_title = bool(re.search(rf"\b{re.escape(fname_lower)}\b", f"{cal.get('title', '')} {m_title}".lower()))
            score += 4.2 if in_title else 2.6
            reasons.append(f"Mentions “{f['name']}”")
        else:
            for term in sorted(id_terms, key=len, reverse=True):
                if len(term) >= 4 and re.search(rf"\b{re.escape(term)}\b", m_text_lower):
                    name_hit = True
                    score += 2.2
                    reasons.append(f"Mentions “{term}”")
                    break

        # 6. Historical token / topic / named-people similarity against meetings in this folder
        if folder_tokens[fid] and m_tokens:
            overlap_score = 0.0
            shared_terms: list[tuple[float, str]] = []
            for tok in m_tokens:
                cnt = folder_tokens[fid].get(tok, 0)
                if cnt <= 0:
                    continue
                df = df_token[tok]
                if n_folders > 1 and df >= n_folders:
                    continue
                idf = math.log((n_folders + 1) / (df + 0.5))
                w = idf * min(1.8, 1.0 + 0.2 * (cnt - 1))
                overlap_score += w
                shared_terms.append((w, tok))
            norm_overlap = overlap_score / max(math.sqrt(len(m_tokens)), 4.0)
            if norm_overlap >= 0.45:
                score += min(4.5, norm_overlap * 2.2)
                if not reasons and not name_hit:
                    shared_terms.sort(reverse=True)
                    top = ", ".join(t for _, t in shared_terms[:3])
                    reasons.append(f"Similar topics to {f['name']} ({top})")

        scored.append((f, round(score, 3), reasons))

    scored.sort(key=lambda item: item[1], reverse=True)
    return scored


def _deterministic_pick(scored: list[tuple[dict, float, list[str]]]) -> Recommendation | None:
    if not scored:
        return None
    top_folder, top_score, reasons = scored[0]
    second_score = scored[1][1] if len(scored) > 1 else 0.0
    margin = top_score - second_score

    # Decisive match: high score and clear separation from runner-up.
    if top_score >= 3.5 and (second_score == 0.0 or margin >= 1.8 or top_score >= second_score * 1.65):
        confidence = min(0.96, round(0.68 + min(top_score, 8.0) * 0.035, 2))
        reason = "; ".join(reasons[:2]) if reasons else f"Matches past meetings in {top_folder['name']}"
        return Recommendation(
            folder_id=top_folder["id"],
            folder_name=top_folder["name"],
            confidence=confidence,
            reason=reason,
            source="signals",
        )
    return None


def _llm_recommend(
    cfg: Config,
    meeting: dict,
    folders: list[dict],
    filed_meetings: list[dict],
    transcript: str | None = None,
) -> Recommendation | None:
    by_folder: dict[str, list[dict]] = defaultdict(list)
    for fm in filed_meetings:
        fid = fm.get("folder_id")
        if fid and fm.get("id") != meeting.get("id"):
            by_folder[fid].append(fm)

    folder_lines: list[str] = []
    valid_ids = {f["id"]: f for f in folders}
    for f in folders:
        fid = f["id"]
        recent = by_folder.get(fid, [])[:5]
        titles = [m.get("title") or m["id"] for m in recent]
        people: Counter[str] = Counter()
        for m in recent:
            for _, display in _attendee_emails(parse_calendar(m.get("calendar_json"))).items():
                people[display] += 1
        desc = f"- id={fid!r}, name={f['name']!r}"
        proj = (f.get("t3_project") or "").strip()
        if proj and not proj.endswith("/.t3/scratch") and proj != "~/.t3/scratch":
            desc += f", project={Path(proj).name!r}"
        if titles:
            desc += f", recent_meetings={titles}"
        if people:
            desc += f", regular_attendees={[p for p, _ in people.most_common(5)]}"
        folder_lines.append(desc)

    cal = parse_calendar(meeting.get("calendar_json"))
    cal_parts: list[str] = []
    if cal.get("title"):
        cal_parts.append(f"Calendar event: {cal['title']}")
    if cal.get("calendar_name"):
        cal_parts.append(f"Calendar: {cal['calendar_name']}")
    attendees = _attendee_emails(cal)
    if attendees:
        att_str = ", ".join(f"{name} <{email}>" if name != email else email for email, name in list(attendees.items())[:10])
        cal_parts.append(f"Attendees: {att_str}")

    body = (meeting.get("summary_md") or "").strip() or (transcript or "").strip()[:2500]
    if not body and not cal_parts and not meeting.get("title"):
        return None

    prompt = (
        "You classify a recorded meeting into the best matching user folder, or null if none clearly fits.\n"
        "Respond with ONLY a JSON object: "
        '{"folder_id": "<id or null>", "confidence": 0.0-1.0, "reason": "<one short sentence under 90 chars>"}\n\n'
        "Folders:\n" + "\n".join(folder_lines) + "\n\n"
        f"Meeting title: {meeting.get('title') or meeting.get('id')}\n"
        + ("\n".join(cal_parts) + "\n" if cal_parts else "")
        + f"\nMeeting notes:\n{body[:3500]}"
    )

    try:
        raw = llm._generate(cfg, prompt, max_tokens=160)
    except Exception:
        return None

    m = re.search(r"\{[\s\S]*\}", raw)
    if not m:
        return None
    try:
        parsed = json.loads(m.group(0))
    except ValueError:
        return None

    fid = parsed.get("folder_id")
    if not isinstance(fid, str) or fid not in valid_ids:
        return None
    try:
        conf = float(parsed.get("confidence", 0.0))
    except (TypeError, ValueError):
        conf = 0.0
    if conf < MIN_LLM_CONFIDENCE:
        return None

    reason = str(parsed.get("reason") or "").strip()
    if not reason:
        reason = f"Matches {valid_ids[fid]['name']} topics"
    return Recommendation(
        folder_id=fid,
        folder_name=valid_ids[fid]["name"],
        confidence=round(min(max(conf, 0.0), 1.0), 2),
        reason=reason[:140],
        source="llm",
    )


def recommend_folder(
    cfg: Config,
    meeting: dict,
    folders: list[dict],
    filed_meetings: list[dict],
    transcript: str | None = None,
    use_llm: bool = True,
) -> Recommendation | None:
    """Return the best folder recommendation for `meeting`, or None if uncertain."""
    if not folders or meeting.get("folder_id"):
        return None

    scored = score_folders(meeting, folders, filed_meetings, transcript=transcript)
    pick = _deterministic_pick(scored)
    if pick is not None:
        return pick

    if use_llm:
        llm_pick = _llm_recommend(cfg, meeting, folders, filed_meetings, transcript=transcript)
        if llm_pick is not None:
            return llm_pick

    # Fallback: if there is a moderate deterministic leader with zero competition, suggest it softly.
    if scored and scored[0][1] >= 2.4 and (len(scored) == 1 or scored[1][1] == 0.0):
        f, s, reasons = scored[0]
        return Recommendation(
            folder_id=f["id"],
            folder_name=f["name"],
            confidence=0.66,
            reason="; ".join(reasons[:2]) if reasons else f"Matches {f['name']}",
            source="signals",
        )
    return None


def _compact_meeting_line(m: dict) -> str:
    """One compact summary line per meeting for batched bulk categorization."""
    mid = m["id"]
    date = (m.get("started_at") or mid)[:10]
    title = re.sub(r"^\d{4}-\d{2}-\d{2}\s+", "", (m.get("title") or mid).strip())
    cal = parse_calendar(m.get("calendar_json"))
    cal_bits: list[str] = []
    if cal.get("calendar_name"):
        cal_bits.append(f"cal={cal['calendar_name']}")
    if cal.get("title") and cal["title"].strip().lower() != title.lower():
        cal_bits.append(f"event={cal['title'].strip()}")
    att_names = list(_attendee_emails(cal).values())
    if att_names:
        cal_bits.append("people=" + ",".join(att_names[:5]))
    summary = (m.get("summary_md") or "").strip()
    snippet = re.sub(r"\s+", " ", summary)[:220]
    parts = [f"id={mid}", f"date={date}", f"title={title!r}"]
    if cal_bits:
        parts.append(" ".join(cal_bits))
    if snippet:
        parts.append(f"notes={snippet!r}")
    return "- " + " | ".join(parts)


def plan_bulk_categorization(
    cfg: Config,
    unfiled_meetings: list[dict],
    existing_folders: list[dict],
    filed_meetings: list[dict],
    t3_projects: list[dict] | None = None,
    max_meetings: int = 80,
) -> dict:
    """Propose folders (reusing existing ones + suggesting new ones) and meeting assignments.

    Returns a reviewable plan without mutating the database.
    """
    candidates = [m for m in unfiled_meetings if not m.get("folder_id")][:max_meetings]
    if not candidates:
        return {
            "folders": [],
            "unassigned_count": 0,
            "total_unfiled": 0,
            "source": "empty",
        }

    existing_by_id = {f["id"]: f for f in existing_folders}
    existing_by_lower = {f["name"].strip().lower(): f for f in existing_folders}
    projects = [p for p in (t3_projects or []) if not p.get("is_scratch")]
    project_roots = {p["workspace_root"] for p in projects if p.get("workspace_root")}
    project_by_lower = {p["title"].strip().lower(): p["workspace_root"] for p in projects if p.get("workspace_root")}

    # Try batched LLM organization first so fresh users with 0 folders get cohesive clusters.
    llm_plan = _llm_bulk_plan(cfg, candidates, existing_folders, projects)
    if llm_plan is not None:
        return _normalize_bulk_plan(
            llm_plan, candidates, existing_by_id, existing_by_lower, project_roots, project_by_lower, source="llm"
        )

    # Deterministic fallback when LLM is unavailable: match existing folders or T3 projects.
    fallback_folders: list[dict] = []
    if existing_folders:
        candidate_folders = existing_folders
    else:
        candidate_folders = [
            {"id": f"new:{i}", "name": p["title"], "t3_project": p.get("workspace_root")}
            for i, p in enumerate(projects)
        ]

    assignments_by_key: dict[str, list[dict]] = defaultdict(list)
    folder_meta: dict[str, dict] = {}
    for m in candidates:
        rec = recommend_folder(cfg, m, candidate_folders, filed_meetings, use_llm=False)
        if rec is None:
            continue
        f_obj = next((f for f in candidate_folders if f["id"] == rec.folder_id), None)
        if f_obj is None:
            continue
        key = f_obj["id"]
        folder_meta[key] = f_obj
        assignments_by_key[key].append({
            "meeting_id": m["id"],
            "meeting_title": m.get("title") or m["id"],
            "started_at": m.get("started_at"),
            "reason": rec.reason,
            "confidence": rec.confidence,
        })

    assigned_ids: set[str] = set()
    for key, items in sorted(assignments_by_key.items(), key=lambda kv: -len(kv[1])):
        f_obj = folder_meta[key]
        existing_id = key if key in existing_by_id else None
        for it in items:
            assigned_ids.add(it["meeting_id"])
        fallback_folders.append({
            "key": key,
            "existing_id": existing_id,
            "name": f_obj["name"],
            "t3_project": f_obj.get("t3_project"),
            "meetings": items,
        })

    return {
        "folders": fallback_folders,
        "unassigned_count": len(candidates) - len(assigned_ids),
        "total_unfiled": len(candidates),
        "source": "signals",
    }


def _llm_bulk_plan(
    cfg: Config,
    candidates: list[dict],
    existing_folders: list[dict],
    t3_projects: list[dict],
) -> dict | None:
    folder_section = (
        "\n".join(
            f"- key={f['id']!r}, name={f['name']!r}"
            + (f", t3_project={f['t3_project']!r}" if f.get("t3_project") else "")
            for f in existing_folders
        )
        if existing_folders
        else "(none yet)"
    )
    project_section = (
        "\n".join(
            f"- title={p['title']!r}, workspace_root={p['workspace_root']!r}"
            for p in t3_projects[:20]
        )
        if t3_projects
        else "(none)"
    )
    meeting_lines = "\n".join(_compact_meeting_line(m) for m in candidates)

    prompt = (
        "You are organizing a user's recorded meetings into clean, purpose-driven folders.\n"
        "Rules:\n"
        "1. Reuse existing folders whenever a meeting clearly belongs in one.\n"
        "2. Propose 2 to 7 concise new folders ONLY for clear recurring themes, companies, clients, or projects among the unfiled meetings.\n"
        "3. If a folder corresponds to one of the user's T3 Code projects below, set its `t3_project` to that project's exact `workspace_root`; otherwise null.\n"
        "4. Only assign a meeting when confident (>= 0.65). Leave ambiguous or one-off calls unassigned.\n"
        "5. Output ONLY valid JSON matching this schema:\n"
        '{"folders": [{"key": "<existing key or new:1>", "name": "<Folder Name>", "t3_project": "<workspace_root or null>"}], '
        '"assignments": [{"meeting_id": "<id>", "folder_key": "<key>", "confidence": 0.0, "reason": "<short reason under 80 chars>"}]}\n\n'
        f"Existing folders:\n{folder_section}\n\n"
        f"User's T3 Code projects:\n{project_section}\n\n"
        f"Unfiled meetings ({len(candidates)}):\n{meeting_lines}"
    )

    try:
        raw = llm._generate(cfg, prompt, max_tokens=min(4096, max(1200, len(candidates) * 70)))
    except Exception:
        return None

    m = re.search(r"\{[\s\S]*\}", raw)
    if not m:
        return None
    try:
        obj = json.loads(m.group(0))
        return obj if isinstance(obj, dict) else None
    except ValueError:
        return None


def _normalize_bulk_plan(
    raw_plan: dict,
    candidates: list[dict],
    existing_by_id: dict[str, dict],
    existing_by_lower: dict[str, dict],
    project_roots: set[str],
    project_by_lower: dict[str, str],
    source: str,
) -> dict:
    meeting_by_id = {m["id"]: m for m in candidates}

    # Normalize folders map keyed by raw key -> canonical descriptor.
    folder_defs: dict[str, dict] = {}
    for raw_f in raw_plan.get("folders") or []:
        if not isinstance(raw_f, dict):
            continue
        key = str(raw_f.get("key") or "").strip()
        name = str(raw_f.get("name") or "").strip()
        if not key and not name:
            continue
        existing = existing_by_id.get(key) or existing_by_lower.get(name.lower())
        if existing:
            canon_key = existing["id"]
            folder_defs[key or canon_key] = {
                "key": canon_key,
                "existing_id": existing["id"],
                "name": existing["name"],
                "t3_project": existing.get("t3_project"),
            }
        else:
            if not name:
                continue
            proj = raw_f.get("t3_project")
            if isinstance(proj, str):
                proj = proj.strip() or None
            else:
                proj = None
            if proj and proj not in project_roots:
                proj = project_by_lower.get(name.lower())
            elif not proj:
                proj = project_by_lower.get(name.lower())
            canon_key = key or f"new:{name.lower()}"
            folder_defs[canon_key] = {
                "key": canon_key,
                "existing_id": None,
                "name": name,
                "t3_project": proj,
            }

    grouped: dict[str, list[dict]] = defaultdict(list)
    canonical_meta: dict[str, dict] = {}
    seen_meetings: set[str] = set()

    for raw_a in raw_plan.get("assignments") or []:
        if not isinstance(raw_a, dict):
            continue
        mid = str(raw_a.get("meeting_id") or "").strip()
        fkey = str(raw_a.get("folder_key") or "").strip()
        if not mid or mid not in meeting_by_id or mid in seen_meetings:
            continue
        try:
            conf = float(raw_a.get("confidence", 0.75))
        except (TypeError, ValueError):
            conf = 0.0
        if conf < MIN_LLM_CONFIDENCE:
            continue
        fdef = folder_defs.get(fkey)
        if fdef is None and fkey in existing_by_id:
            ex = existing_by_id[fkey]
            fdef = {
                "key": ex["id"],
                "existing_id": ex["id"],
                "name": ex["name"],
                "t3_project": ex.get("t3_project"),
            }
        if fdef is None:
            continue
        seen_meetings.add(mid)
        m = meeting_by_id[mid]
        ckey = fdef["key"]
        canonical_meta[ckey] = fdef
        reason = str(raw_a.get("reason") or "").strip()[:120] or f"Matches {fdef['name']}"
        grouped[ckey].append({
            "meeting_id": mid,
            "meeting_title": m.get("title") or mid,
            "started_at": m.get("started_at"),
            "reason": reason,
            "confidence": round(min(max(conf, 0.0), 1.0), 2),
        })

    out_folders: list[dict] = []
    for ckey, items in sorted(grouped.items(), key=lambda kv: -len(kv[1])):
        meta = canonical_meta[ckey]
        out_folders.append({
            "key": meta["key"],
            "existing_id": meta["existing_id"],
            "name": meta["name"],
            "t3_project": meta["t3_project"],
            "meetings": items,
        })

    return {
        "folders": out_folders,
        "unassigned_count": len(candidates) - len(seen_meetings),
        "total_unfiled": len(candidates),
        "source": source,
    }
