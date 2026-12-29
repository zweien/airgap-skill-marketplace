# Keep SkillHub authoritative for public visibility in the mirror portal

The portal will expose one read-only catalog over the existing services. It will refresh npm, Python and DSH entries from locally available artifacts after import, and check Skill and Suite publication and public visibility with SkillHub at query time. A single static export would retain withdrawn information because approvals, takedowns and visibility changes can occur independently of imports.

## Consequences

When SkillHub cannot confirm public visibility, the portal must withhold those entries, including on direct links and in featured resources. Other resource types remain searchable.
