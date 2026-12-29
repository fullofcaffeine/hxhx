package hxhx.macro;

import TypedFeatureRoots.TypedFeatureRootSet;

/** A newly retained member may activate another @:ifFeature edge, including in a different module. */
function retain(roots:TypedFeatureRootSet):TypedFeatureRootSet {
	final pending = [];
	for (module in roots.program.getTypedModules())
		for (cls in module.getTypedClasses())
			for (fn in cls.getFunctions())
				for (raw in fn.getDeclaration().getMetadata())
					if (StringTools.startsWith(raw, "@:ifFeature("))
						for (entry in MacroBuildFieldsExport.parseMetadataEntries([raw], {file: module.getParsed().getFilePath(), min: 0, max: 0}))
							for (arg in entry.params)
								switch arg.expr {
									case EConst(CString(feature, _)):
										pending.push({feature: feature, fn: fn});
									case _:
										throw new MacroTypeUnsupported("nonliteral @:ifFeature");
								}
	var live = TypedFeatureMemberClosure.retain(roots);
	while (pending.length > 0) {
		final active = new TypedFeatureDiscovery(live).namesFor(roots.program);
		final added = pending.filter(item -> active.contains(item.feature) && !live.functions.contains(item.fn));
		if (added.length == 0)
			break;
		for (item in added)
			roots.functions.push(item.fn);
		live = TypedFeatureMemberClosure.retain(roots);
	}
	return live;
}
