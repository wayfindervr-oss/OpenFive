"""Action results / damages readers (converter/melee_data.py), synthetic XML."""

import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from melee_data import parse_damages, parse_results  # noqa: E402

RESULTS = """<?xml version="1.0"?><CActionResultContainer><aActionResults>
<Item type="CActionResult"><Name>AR_forward_short_knife</Name><Priority value="500" />
<ClipSet>melee@knife@streamed_core</ClipSet><Anim>knife_short_range_0</Anim><AnimBlendInRate value="0.125" />
<ResultAttrs>RA_IS_STANDARD_ATTACK</ResultAttrs><DamageAndReaction>DAR_knife</DamageAndReaction><Sound>MELEE_COMBAT_KNIFE</Sound></Item>
<Item type="CActionResult"><Name>AR_hitby_forward_short</Name><ClipSet>melee@unarmed@streamed_core</ClipSet>
<Anim>hit_heavy_punch_a</Anim><ResultAttrs>RA_IS_HIT_REACTION</ResultAttrs><DamageAndReaction /></Item>
</aActionResults></CActionResultContainer>"""

DAMAGES = """<?xml version="1.0"?><CDamageAndReactionContainer><aDamageAndReactions>
<Item type="CDamageAndReaction"><Name>DAR_knife</Name><OnHitDamageAmountMin value="75.000000" />
<OnHitDamageAmountMax value="75.000000" /><DamageReactionAttrs>DRA_KNOCK_OFF_PROPS DRA_FATAL_SHOT</DamageReactionAttrs></Item>
</aDamageAndReactions></CDamageAndReactionContainer>"""


def test_results_and_damages() -> None:
    r = parse_results(RESULTS)
    assert r["AR_forward_short_knife"]["Anim"] == "knife_short_range_0"
    assert r["AR_forward_short_knife"]["DamageAndReaction"] == "DAR_knife"
    assert r["AR_hitby_forward_short"]["ResultAttrs"] == "RA_IS_HIT_REACTION"
    d = parse_damages(DAMAGES)
    assert d["DAR_knife"] == {"min": 75.0, "max": 75.0, "attrs": ["DRA_KNOCK_OFF_PROPS", "DRA_FATAL_SHOT"]}
