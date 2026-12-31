# Claude capabilities for apartment furniture layout and electrical point planning (checked 31 Dec 2026)

Source-quality note: pages from platform.claude.com, support.claude.com and github.com were opened and read. arxiv.org, aecfoundry.com and roomsketcher.com were not reachable from the research session, and Trimble, Andon Labs and other third-party pages were not opened. Anything marked **[search summary only]** comes from a search-result summary and was not checked against the page.

## What do Anthropic's docs say about image/PDF understanding and its limits?

### Takeaway
Claude can read a floor plan as a photo, image or PDF page, but Anthropic says its spatial and coordinate output is approximate, its counting may be wrong, and it should not be used for tasks needing perfect precision without human checking.

### Cited Findings
- Official limitation, verbatim: "**Spatial reasoning:** Claude's coordinate and localization outputs are approximate... verify outputs before relying on them." — [Vision docs](https://platform.claude.com/docs/en/build-with-claude/vision)
- "**Counting:** Claude can give approximate counts of objects in an image but might not always be precisely accurate, especially with large numbers of small objects." — [Vision docs](https://platform.claude.com/docs/en/build-with-claude/vision)
- "**Accuracy:** Claude might hallucinate or make mistakes when interpreting low-quality, rotated, or very small images under 200 pixels." Also: "Do not use Claude for tasks requiring perfect precision... without human oversight." — [Vision docs](https://platform.claude.com/docs/en/build-with-claude/vision)
- Image advice: clear, not blurry, text legible and not too small; large images are downscaled, which can make small text less legible, so consider cropping. — [Vision docs](https://platform.claude.com/docs/en/build-with-claude/vision)
- Resolution tiers: Claude 4.7 and later models see up to 2,576 px on the long edge; older ones 1,568 px. Larger images are downsized. — [Vision docs](https://platform.claude.com/docs/en/build-with-claude/vision)
- "Small elements lose precision when an image is downscaled: for fine targets, crop the region of interest and send the crop." — [Coordinates docs](https://platform.claude.com/docs/en/build-with-claude/vision-coordinates)
- Claude "cannot generate, produce, edit, manipulate, or create images" (image understanding only). — [Vision docs FAQ](https://platform.claude.com/docs/en/build-with-claude/vision)
- PDFs: each page is converted to an image, and its text is extracted alongside. Same vision limitations apply. Advice: rotate pages upright, keep text legible. — [PDF docs](https://platform.claude.com/docs/en/build-with-claude/pdf-support)
- In the API, each PDF page image uses at most 1,568 visual tokens on every model (standard resolution tier), even on high-resolution models. — [PDF docs](https://platform.claude.com/docs/en/build-with-claude/pdf-support)
- claude.ai chat uploads: PDF, DOCX, CSV, TXT, HTML and others, plus JPEG, PNG, GIF, WebP images; up to 500MB per file, 20 files per chat; images up to 8000x8000 px, 1000x1000 or larger recommended; PDFs of up to 100 pages get visual analysis. DWG/DXF are not listed. — [Uploading files](https://support.claude.com/en/articles/8241126-uploading-files-to-claude)

### Inferences
- For a one-page plan with small dimension numbers, a sharp, upright, high-resolution PNG/JPG (plus close-up crops of each room) is likely better than a PDF, because of the PDF page cap documented for the API. Whether the claude.ai app uses the same cap is not stated.
- A layperson should treat every number Claude "reads" off the drawing as unconfirmed until they check it. They should type the key dimensions in text.
- HEIC photos (iPhone default) are not in the supported list, so may need converting to JPG.

### Gaps
- No official statement about floor plans or measurement reading specifically.
- No official guidance on reading Arabic handwriting or Arabic-Indic digits on sketches was found (not searched in depth).

## What outputs can Claude produce, and on which surfaces?

### Takeaway
Claude can draw a to-scale plan as code (SVG/HTML, or Python-generated PNG/PDF), build an interactive planner, and make PDF/Excel/Word files (e.g., socket and furniture lists); it cannot paint a photorealistic "after" picture itself. Web/desktop is the fullest surface.

### Cited Findings
- Code execution and file creation: web, Desktop, iOS and Android, on all plans (Free included). Creates .xlsx, .pptx, .docx, PDF, plus Python scripts, PNG chart images, .csv, .md, .html. 30MB file limit; uses more of plan usage than normal chat. — [Create and edit files](https://support.claude.com/en/articles/12111783-create-and-edit-files-with-claude)
- Artifacts (single-page sites, diagrams, small interactive tools): available on all plans, require "Create and edit files" enabled. Web and Desktop are the most complete; on iOS/Android you can request a design, deck or doc, view and edit it in the Artifacts tab, but sharing settings need web/desktop. — [Artifacts help](https://support.claude.com/en/articles/9487310-what-are-artifacts-and-how-do-i-use-them)
- Design template is on all plans; "3D Builds" is beta on Pro, Max, Ultra. — [Artifacts help](https://support.claude.com/en/articles/9487310-what-are-artifacts-and-how-do-i-use-them)
- Custom inline visuals (interactive HTML, beta) work in chat on web and desktop but **do not render in the iOS or Android apps**; they can be downloaded as .svg/.html or saved as artifact. — [Custom visuals](https://support.claude.com/en/articles/13979539-custom-visuals-in-chat-and-cowork)
- Skills (reusable instruction packs) are on Free through Enterprise, require code execution, and custom ones are uploaded as ZIP via Customize > Skills. **[search summary only]** — [Use skills in Claude](https://support.claude.com/en/articles/12512180-use-skills-in-claude)
- A skill search of the claude.ai catalog available to the research session for "floor plan / interior design / furniture layout / electrical plan" returned nothing (tool result, no URL). Third-party open-source example: **flat-planner** (for Claude Code/Codex, needs Node): hand sketch + room photos + tape measurements become a measured 3D model; checks overlaps, door/drawer swings, radiator/boiler clearance, 60/80 cm walkways, bed access, sockets near nightstands, desk daylight. Very young repo (6 commits, 3 stars at time of check), aimed at technical users. — [flat-planner](https://github.com/khdoex/flat-planner)
- **Trimble SketchUp connector** for Claude (announced 28 Apr 2026): builds 3D models from descriptions; accepts sketches, photos, floor plans and dimensions as context; needs Trimble ID; one report says a free entitlement saves up to 30 models. **[search summary only]** — [Trimble announcement](https://news.trimble.com/2026-04-28-Trimble-Links-SketchUp-with-Anthropics-Claude,-Bringing-New-Conversational-AI-powered-Capabilities-to-3D-Modeling); [SketchUp blog](https://sketchup.trimble.com/en/blog/article/sketchup-claude-connector). The connector exists in the registry with tools build_model, get_docs, save_model (tool result).
- Blender and Autodesk Fusion connectors launched the same day; Fusion needs a Fusion subscription; Blender exposes its Python API. **[search summary only]** — [9to5Mac](https://9to5mac.com/2026/04/28/anthropic-releases-9-new-claude-connectors-for-creative-tools-including-blender-and-adobe/)
- CAD files: the Python library ezdxf reads/writes DXF but not DWG directly; DWG needs the external ODA File Converter. **[search summary only]** — [ezdxf docs](https://ezdxf.readthedocs.io/en/stable/introduction.html)

### Inferences
- Recommended route for a layperson: claude.ai on a computer (or desktop app). Ask for a to-scale SVG/HTML artifact or a Python-drawn PDF, with a grid, scale bar, every dimension labelled, and a separate electrical layer/table (point, room, wall, distance from corner, height). Code-drawn output is geometrically exact with respect to the numbers given; errors come from wrong input numbers or wrong interpretation of the plan.
- SketchUp/Fusion/Blender are overkill for most laypeople; SketchUp is the most relevant if 3D is wanted.
- With a CAD file, the easiest path is exporting to PDF/PNG (or DXF, which Claude's code execution could likely parse; not verified in claude.ai).
- An electrical "plan" from Claude is a planning sketch for discussion with an electrician, not a certified electrical design.

### Gaps
- No official statement that claude.ai can open DXF/DWG uploads.
- Whether ezdxf is preinstalled in claude.ai's sandbox was not verified.
- Whether connectors like SketchUp are available on the free plan and on mobile was not confirmed from an official source.
- No Anthropic documentation specific to floor plans or electrical plans.

## What do independent tests and user reports say about floor plan reading accuracy?

### Takeaway
Vision models are good at counting bedrooms and toilets on floor plans but poor at exact counts of doors, windows and rooms/spaces; newer models do better at some spatial tasks, but door/window reading should always be checked by the user.

### Cited Findings
- AECV-Bench (AEC drawings, 120 residential floor plans, object counting). Exact-match accuracy computed for these notes from the repo's raw CSVs (repo last commit 4 Aug 2026); "exact" means the count matched ground truth exactly. — [AECV-Bench repo](https://github.com/AECFoundry/AECV-Bench)

| Model | Doors | Windows | Spaces | Bedrooms | Toilets |
|---|---|---|---|---|---|
| Claude Fable 5 | 36% | 29% | 17% | 93% | 82% |
| Claude Opus 4.8 | 15% | 15% | 21% | 88% | 77% |
| Claude Opus 4.7 | 13% | 14% | 15% | 93% | 78% |
| Claude Opus 4.6 | 22% | 17% | 18% | 88% | 76% |
| Claude Sonnet 4.6 | 21% | 12% | 22% | 74% | 72% |
| Gemini 3.5 Flash | 43% | 39% | 14% | 93% | 82% |
| GPT-5.5 | 30% | 28% | 14% | 92% | 77% |

- Mean absolute counting error for Claude Fable 5: about 1.3 doors, 2.0 windows and 2.4 spaces per plan (same computation). — [AECV-Bench repo](https://github.com/AECFoundry/AECV-Bench)
- The repo has no results for Claude Opus 5.x or Sonnet 5.x. A GitHub issue says five recent models (incl. Opus 5.6, Sonnet 5.6) agreed on counts that differ from the ground truth, so some ground-truth labels may be wrong (unconfirmed). **[search summary only]** — [Issue #7](https://github.com/AECFoundry/AECV-Bench/issues/7)
- AECV-Bench paper: door and window counting remains unsolved, with substantial proportional errors. **[search summary only]** — [arXiv 2601.04819](https://arxiv.org/pdf/2601.04819)
- Blueprint-Bench 2 (reconstruct an apartment's floor plan from about 20 interior photos, scored mainly on room connectivity; a different task from reading a drawing): Andon Labs page reportedly shows Claude Opus 5.6 first at 0.633 vs human baseline 0.586 (human figure from only 12 of 50 apartments). Aggregator sites give conflicting Claude numbers. **[search summary only]** — [Andon Labs](https://andonlabs.com/evals/blueprint-bench-2). The original 2025 Blueprint-Bench found most models at or below a random baseline. **[search summary only]** — [arXiv 2509.25229](https://arxiv.org/pdf/2509.25229)
- FloorplanQA (reasoning on structured JSON/XML layouts): reportedly, image-only inputs fell to 19–40% accuracy and layout optimisation/planning tasks scored 5–45%; model versions tested unknown. **[search summary only]** — [FloorplanQA](https://olddelorean.github.io/FloorplanQA/)
- RoomSketcher test (a floor-plan software vendor, so has an interest): Claude's layouts mostly made sense and targeted edits worked well, but there were inconsistent proportions, overlaps and a desk chair outside the room. **[search summary only]** — [RoomSketcher](https://www.roomsketcher.com/blog/can-claude-create-floor-plans/)
- Roomagen comparison (vendor): Claude read a room photo and drew a layout to scale with correct sizes, but could not return a restyled photo of the room. **[search summary only]** — [Roomagen](https://roomagen.com/blog/claude-vs-chatgpt-interior-design)

### Inferences
- Practical workflow supported by the evidence:
  1. **Inputs**: clear, straight-on, upright photo/scan of the whole plan; crops of each room; typed measurements (each wall, door width and swing side, window width and sill height, ceiling height, columns/beams) taken with a tape measure, in one unit (cm); furniture list with length x width x height; existing sockets, switches, light points, AC, water points (photos); who uses each room and which appliances need power.
  2. **Read-back first**: ask Claude to list every room, door, window and dimension it sees as a table, mark anything guessed, and ask about unclear items. Correct it before any layout. (flat-planner uses the same idea: source tags per value and cross-checks that wall parts add up to the whole — [flat-planner](https://github.com/khdoex/flat-planner).)
  3. **Empty plan to scale**: have Claude draw only walls/doors/windows via code; user compares it with the original and verifies 2–3 known distances.
  4. **Furniture**: 2–3 options, with a code check for overlaps, door swings and walkway widths; user tests key pieces with masking tape on the floor.
  5. **Electrical**: after furniture is fixed, place sockets/switches/lights relative to furniture; output a table per point; electrician reviews loads, wiring, breakers and earthing.
- Door swings and window positions are the items most likely to be misread, so ask the user to confirm them one by one.
- Benchmarks of older models probably understate current ones, but no floor-plan counting results for the newest Sonnet/Opus 5.x were found, so no improvement figure should be claimed.

### Gaps
- No benchmark found measuring accuracy of reading **dimensions/scale** from floor plans, for any current Claude model.
- No tests found on hand-drawn sketches, Arabic-labelled plans, or electrical-point planning by LLMs.
- No credible independent (non-vendor) end-user account of apartment furnishing plus electrical planning with Claude was verified.
