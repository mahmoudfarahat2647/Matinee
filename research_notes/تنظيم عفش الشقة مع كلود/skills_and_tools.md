# Skills, plugins and connectors for floor plans, furniture layout, interior design and home electrical planning (checked 31 Dec 2026)

How to read this: GitHub figures (stars, created, last push) come from the GitHub search API on 31 Dec 2026. "Catalog search" means a search of the claude.ai plugin directory or connector registry made from this research session. Those results have no per-item public URL, and the registry search covers only part of the directory. No tool below was installed or tested.

## Does Anthropic ship an official skill or plugin for this?

### Takeaway
No. I found no Anthropic-made skill or plugin for floor plans, furniture layout, interior design or home electrical planning. The useful official pieces are generic (skill-creator, built-in file and image handling), plus third-party items listed in Anthropic's directory.

### Cited Findings
- The `anthropics/skills` repo lists 19 skills: academy-guide, algorithmic-art, brand-guidelines, canvas-design, claude-api, discernment-nudge, doc-coauthoring, docx, frontend-design, internal-comms, mcp-builder, pdf, pptx, skill-creator, slack-gif-creator, theme-factory, web-artifacts-builder, webapp-testing, xlsx. None is about floor plans, interiors or electrical work. — [anthropics/skills](https://github.com/anthropics/skills/tree/main/skills)
- The repo says its skills are "for demonstration and educational purposes only" and that the example skills are already available to paid plans on claude.ai. — [README](https://raw.githubusercontent.com/anthropics/skills/main/README.md)
- Catalog search for "floor plan / interior design / furniture / electrical / CAD" returned one Anthropic plugin, "Design". It is for UI/UX product design (critique, design systems, UX writing, accessibility), not interiors. — [Anthropic knowledge-work-plugins, design](https://github.com/anthropics/knowledge-work-plugins)
- A search of claude.ai skills with the same topics returned nothing (catalog search, 31 Dec 2026). — [claude.ai](https://claude.ai)

### Inferences
- "In Anthropic's directory" does not mean "made by Anthropic". The directory labels publishers as anthropic, partner or community.

### Gaps
- I could not list the full `anthropics/claude-plugins-official` repo (GitHub access from this session is limited to the session's own repo), so the "no official plugin" finding rests on the catalog search.

## Which community skills, plugins, connectors and MCP servers exist?

### Takeaway
There are many, but most are new, small and built for Claude Code (a developer tool). For a layperson on claude.ai the easiest options are: a skill ZIP such as Kasiopa Home Plans (floor plan plus electrical circuits), a directory plugin such as Pagespool Floor Plan Design, or the SketchUp connector. None is proven, and none certifies electrical work.

### Cited Findings

**A. In Anthropic's directories (point-and-click install; third-party)**
- **Trimble SketchUp connector** (verified developer, Trimble). Makes and iterates 3D models from text or images, e.g. "a room addition, a piece of furniture, a site concept"; tools build_model, get_docs, save_model; sign-in required. — [Claude marketplace page](https://claude.com/marketplace/connectors/sketchup)
- Announced 28 April 2026; needs a Claude account and a Trimble ID. — [Trimble press release](https://news.trimble.com/2026-04-28-Trimble-Links-SketchUp-with-Anthropics-Claude,-Bringing-New-Conversational-AI-powered-Capabilities-to-3D-Modeling)
- Per a search summary of Trimble's blog: new users get a free entitlement to save up to 30 models; more needs a paid plan. — [SketchUp blog](https://sketchup.trimble.com/en/blog/article/sketchup-claude-connector)
- **Pagespool "Floor Plan Design" plugin** (partner tier). "Describe the rooms and get a floor plan to scale, with doors, windows and dimensions, as DWG, DXF and PDF." Added to the directory 30 Dec 2026 (catalog search). Repo: MIT, 6 stars; 5 free runs per connector, then 2 a day free, or $9/month unlimited; runs on remote servers (api.pagespool.com). — [pagespool repo](https://github.com/pagespool-com/pagespool)
- **Pagespool "Electrical Wiring Diagram Design"** (same publisher, added 30 Dec 2026): "Wiring diagrams to print, from your description: panels, light switches, motors with contactors, PLCs and sensors." **"CAD Drawing Design"**: 2D drawings of plates, parts, signs. — [pagespool repo](https://github.com/pagespool-com/pagespool)
- **"Interior Design AI"** by MegaScenes (partner tier): turns a room brief into a top-down furniture plan with a style palette, saved in a MegaScenes library (remote server; added 19 Dec 2026). Catalog search; repo not opened. — [megascenes-app/claude-plugins](https://github.com/megascenes-app/claude-plugins)
- **Aircad** (community tier): 2D drawings and 3D models in chat without knowing CAD; DWG, DXF, STEP, 3DM, PDF import/export; remote server. Catalog search. — [claude.ai/plugins](https://claude.ai/plugins)
- **NYA Interior Design** (community): project workflows for professional interior designers using NYA; not a layout tool. **Architecture & Built Environment Academy** (community, 73 skills, includes "interior-architecture-design" and "lighting-design"): aimed at professionals and universities. Catalog search. — [claude.ai/plugins](https://claude.ai/plugins)

**B. Community skills on GitHub (download and upload or install yourself)**
- **kasiopajg/kasiopa-home-plans**: 7 stars, MIT, created and last pushed 29 Sep 2026. Turns a description, photo or hand sketch into a 2D floor plan with electrical circuits, consumer-unit diagram, plumbing, IT, smart home and more, as one offline HTML editor. Works on claude.ai (upload release ZIP), Claude Code and API. Electrical profiles: NF C 15-100 (France), REBT (Spain), BS 7671 (UK), generic IEC 60364. Replies in the user's language (Arabic not named). States it is "not an electrical design tool and does not certify anything"; fixed wiring and panels need qualified professionals. — [repo](https://github.com/kasiopajg/kasiopa-home-plans)
- **gitkvash/home-design-toolkit**: 3 stars, MIT, 21 Nov 2026. 11 skills (survey, layout clearances, interiors, kitchen, bathroom, lighting planning, quantities, 3D room viewer). Claude Code: `/plugin marketplace add gitkvash/home-design-toolkit` then `/plugin install home-design@home-design-toolkit`; needs Node 18+. Says it gives "planning aids, not structural, electrical, gas or waterproofing engineering"; photo-derived sizes are only about ±5–10 cm, so use a tape measure. — [repo](https://github.com/gitkvash/home-design-toolkit)
- **brittiaa/home-3d-planner-skill**: 0 stars, MIT, 2 Dec 2026. Walkable 3D flat from a floor plan and product photos, with 30+ interior-design rules (circulation, clearances, door swings, kitchen triangle). Needs Python 3 and Node to build. — [repo](https://github.com/brittiaa/home-3d-planner-skill)
- **Mousa2036/image-plan-to-autocad**: sketch/photo/PDF plan to layered DXF/DWG and A3 PDF; 0 stars, pushed 30 Dec 2026, license unclear. — [repo](https://github.com/Mousa2036/image-plan-to-autocad)
- **hiteshshetty-dev/indian-home-decor** (0 stars, 28 Dec 2026): decor advice for homes in India. — [repo](https://github.com/hiteshshetty-dev/indian-home-decor)
- **ibukhari-commits/arabic-construction-skills** (1 star, 31 Oct 2026): Arabic right-to-left skills for contractors and interior studios (quotes, letters, plan analysis); business-oriented, not a furniture planner. — [repo](https://github.com/ibukhari-commits/arabic-construction-skills)
- **voronindenis5/furniture-fit-checker** (0 stars, 20 Aug 2026): "will it fit?" door/hall/stair clearance and room layout. — [repo](https://github.com/voronindenis5/furniture-fit-checker)

**C. MCP servers for design programs (desktop, technical setup)**
- **grimashevich/sweethome3d-mcp-server**: 123 stars, GPL-2.0, pushed 25 Dec 2026. Plugin inside the free Sweet Home 3D program; Claude can draw walls, place furniture, render. Install `sh3d-mcp-plugin-1.3.0.sh3p` from Releases; needs Sweet Home 3D 7.x and Java 8+; Node.js for Claude Desktop. Mac App Store build cannot open the port; Microsoft Store build hides the furniture catalog. Token protection is OFF by default, so any program on the computer can control it until "Require a token" is enabled. — [repo](https://github.com/grimashevich/sweethome3d-mcp-server)
- **3dneweraai/3d-new-era-ai**: 450 stars, Apache-2.0, pushed 29 Dec 2026. Sweet Home 3D alternative with built-in MCP server (walls, furniture, lighting and ergonomics checks, photo renders). — [repo](https://github.com/3dneweraai/3d-new-era-ai)
- **ChanMeng666/archlang**: 492 stars, MIT, 31 Dec 2026; floor plans as code, exports SVG/DXF/PDF. **kafk3d/floorcery**: 18 stars, MIT, 29 Dec 2026; free browser floor-plan and 3D room planner with sunlight simulator and MCP server. — [archlang](https://github.com/ChanMeng666/archlang), [floorcery](https://github.com/kafk3d/floorcery)
- **SketchUp community MCPs**: mhyrr/sketchup-mcp (669 stars, no license, last push 25 Apr 2026). — [repo](https://github.com/mhyrr/sketchup-mcp)
- **AutoCAD**: puran-water/autocad-mcp (806 stars, MIT, 19 Dec 2026; AutoCAD on Windows or headless DXF). — [repo](https://github.com/puran-water/autocad-mcp)

### Inferences
- For this user the realistic order is: (1) just upload a photo of the plan with room measurements to normal Claude chat; (2) add one claude.ai-friendly skill or directory plugin if a to-scale drawing is wanted; (3) Sweet Home 3D + MCP only if comfortable installing desktop software. AutoCAD tools are overkill.
- Star counts are small for most home-planning skills and several repos are days or weeks old: treat as experiments.
- A wiring *diagram* (schematic) tool is different from an electrical *plan* (where sockets and switches go relative to furniture). The latter is what furniture layout affects; Kasiopa and a custom skill fit better than the Pagespool wiring plugin.

### Gaps
- No Egypt-specific home-electrical skill found (no Egyptian electrical code profile in any item seen). Searches for "electrical layout claude skill" and "furniture layout skill" on GitHub returned nothing relevant.
- Quality and accuracy of all items untested; no independent reviews found.
- I did not confirm whether skills that need Node, Blender or internet downloads run fully inside claude.ai's sandbox.
- Release date of Sweet Home 3D MCP 1.3.0 not shown.

## How does a non-developer enable or upload a skill, and how to make their own?

### Takeaway
Turn on code execution in settings, then upload a ZIP or install from the directory; no coding needed. The easiest way to make your own is to ask Claude, with the skill-creator skill enabled, to build one from a plain description of your flat and your rules.

### Cited Findings
- Skills are available on Free, Pro, Max, Ultra, Team and Enterprise plans and require code execution. Individuals: Settings > Capabilities > turn on code execution and file creation; then toggle skills on or off. — [Use skills in Claude](https://support.claude.com/en/articles/12512180-use-skills-in-claude)
- Upload a custom skill (current article): ZIP the skill folder; open "Plugins" in the sidebar (claude.ai/plugins) > "Add" > "Upload plugin" > choose the ZIP. Cowork directory install: Customize (or Explore) > "+" > Skills tab > Install. — [same article](https://support.claude.com/en/articles/12512180-use-skills-in-claude)
- Menu names differ between sources: other help versions say Customize > Skills > "+" > Upload a skill ([help search result](https://support.claude.com/en/articles/12512180-using-skills-in-claude)); Kasiopa's README says Settings > Capabilities > Skills > Upload skill ([repo](https://github.com/kasiopajg/kasiopa-home-plans)). The UI has moved over time.
- Make a skill by conversation: enable "skill-creator", describe your workflow in chat, Claude builds the files and packages a ZIP, you download and upload it, and ask Claude to revise if needed (from search-result summary; page itself not fetchable). — [How to create a skill through conversation](https://support.claude.com/en/articles/12599426-how-to-create-a-skill-with-claude-through-conversation)
- Manual structure: a folder with a SKILL.md file that starts with a `name` (up to 64 characters) and a `description` (up to 1,024 characters, saying what it does and when to use it); ZIP with the folder itself at the root, folder name matching the skill. — [How to create custom skills](https://support.claude.com/en/articles/12512198-how-to-create-custom-skills)
- Connectors: pick from the directory > "Connect"/"Install" > sign in. Custom connector: Connectors page > Add > Custom > Web > paste remote MCP server URL; Free plan is limited to one custom connector. Custom connectors are reached from Anthropic's cloud, so a server on your own computer will not work this way. — [Connectors help](https://support.claude.com/en/articles/11176164)

**Safety cautions**
- Install skills only from trusted sources; they may run code or install third-party packages; risks named are prompt injection and data theft. Review bundled files, dependencies and any instructions to contact external networks first. — [Use skills in Claude](https://support.claude.com/en/articles/12512180-use-skills-in-claude)
- Connecting a service lets Claude access and possibly change data there; connected services process data on their own servers under their own terms. — [Connectors help](https://support.claude.com/en/articles/11176164)
- Directory verification is not a full security audit (per search summary). — [Connector verification](https://claude.com/docs/connectors/verification)
- Electrical: the community tools themselves say they do not certify anything; wiring and panels need a qualified electrician. — [Kasiopa](https://github.com/kasiopajg/kasiopa-home-plans), [home-design-toolkit](https://github.com/gitkvash/home-design-toolkit)

### Inferences
- Suggested custom skill for this user (my design, not an existing product), e.g. name `shaqti-furniture-planner`. Contents of SKILL.md: ask for room dimensions, door/window positions and swing, existing sockets/switches/AC/data points, furniture list with sizes; never guess a measurement from a photo without confirmation; keep walking clearances; keep big furniture from blocking sockets, panel and AC; produce a to-scale drawing plus a table of proposed sockets/switches per room; answer in Egyptian Arabic; always say a licensed electrician must check loads, wire sizes and breakers.
- A ready Arabic prompt to start it: "عايز أعمل skill ينظم عفش شقتي من الرسمة ويحدد أماكن الفيش والمفاتيح، اسألني على المقاسات الأول".
- A floor plan reveals home details; remove names and address before sending it to a third-party plugin or server.
- A claude.ai Project with the plan and measurements attached is a simpler alternative to a skill for a one-off flat.

### Gaps
- academy.claude.com (where the skill-creation tutorial now redirects) was not reachable from this session.
- I did not verify where the skill-creator toggle sits in today's UI, or whether a Free-plan user sees the "Upload plugin" button.
