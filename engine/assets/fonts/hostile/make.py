"""Builds the hostile test fonts from Noto Naskh Arabic. Run with fontTools 4.69.1: python3 make.py

grow.ttf    24 lookups each turn beh into two behs, so 10 behs would become 167 million glyphs.
recurse.ttf one lookup turns "beh beh" back into itself on both glyphs, so the work doubles at each of 64 levels.
"""
import io
from fontTools import subset
from fontTools.ttLib import TTFont, newTable
from fontTools.otlLib import builder as ob
from fontTools.ttLib.tables import otTables as ot


def base():
    font = TTFont("../NotoNaskhArabic-Regular.ttf", recalcTimestamp=False)
    opts = subset.Options()
    opts.layout_features = []
    opts.notdef_outline = True
    s = subset.Subsetter(opts)
    s.populate(unicodes=[0x20, 0x627, 0x628])
    s.subset(font)
    for t in ("GSUB", "GPOS", "GDEF"):
        if t in font:
            del font[t]
    return font


def gsub(font, lookups, feature_lookups):
    table = newTable("GSUB")
    g = table.table = ot.GSUB()
    g.Version = 0x00010000
    g.LookupList = ot.LookupList()
    g.LookupList.Lookup = lookups
    g.LookupList.LookupCount = len(lookups)
    g.FeatureList = ot.FeatureList()
    rec = ot.FeatureRecord()
    rec.FeatureTag = "ccmp"
    rec.Feature = ot.Feature()
    rec.Feature.LookupListIndex = feature_lookups
    rec.Feature.LookupCount = len(feature_lookups)
    g.FeatureList.FeatureRecord = [rec]
    g.FeatureList.FeatureCount = 1
    g.ScriptList = ot.ScriptList()
    srec = ot.ScriptRecord()
    srec.ScriptTag = "arab"
    srec.Script = ot.Script()
    srec.Script.DefaultLangSys = ot.LangSys()
    srec.Script.DefaultLangSys.ReqFeatureIndex = 0xFFFF
    srec.Script.DefaultLangSys.FeatureIndex = [0]
    srec.Script.DefaultLangSys.FeatureCount = 1
    srec.Script.LangSysRecord = []
    srec.Script.LangSysCount = 0
    g.ScriptList.ScriptRecord = [srec]
    g.ScriptList.ScriptCount = 1
    font["GSUB"] = table


def save(font, name):
    buf = io.BytesIO()
    font.save(buf)
    # Save again from the bytes so that the file does not depend on in-memory state.
    TTFont(io.BytesIO(buf.getvalue()), recalcTimestamp=False).save(name)


beh = base().getBestCmap()[0x628]

font = base()
lookups = [ob.buildLookup([ob.buildMultipleSubstSubtable({beh: [beh, beh]})]) for _ in range(24)]
gsub(font, lookups, list(range(24)))
save(font, "grow.ttf")

font = base()
rule = ot.ChainContextSubst()
rule.Format = 3
rule.BacktrackGlyphCount = 0
rule.BacktrackCoverage = []
rule.InputGlyphCount = 2
rule.InputCoverage = [ob.buildCoverage([beh], font.getReverseGlyphMap()), ob.buildCoverage([beh], font.getReverseGlyphMap())]
rule.LookAheadGlyphCount = 0
rule.LookAheadCoverage = []
records = []
for at in (0, 1):
    r = ot.SubstLookupRecord()
    r.SequenceIndex = at
    r.LookupListIndex = 0
    records.append(r)
rule.SubstLookupRecord = records
rule.SubstCount = 2
lookup = ot.Lookup()
lookup.LookupType = 6
lookup.LookupFlag = 0
lookup.SubTable = [rule]
lookup.SubTableCount = 1
gsub(font, [lookup], [0])
save(font, "recurse.ttf")
