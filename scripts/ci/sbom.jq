  def package_spdxid: "SPDXRef-Package-" + (.id | gsub("[^A-Za-z0-9.-]"; "-"));
  . as $metadata
  | ($metadata.packages | map({id: .id, spdxid: package_spdxid})) as $ids
  | ($metadata.packages | map({
      name: .name,
      SPDXID: package_spdxid,
      versionInfo: .version,
      downloadLocation: "NOASSERTION",
      filesAnalyzed: false,
      licenseConcluded: "NOASSERTION",
      licenseDeclared: (if (.license // "") == "" then "NOASSERTION" else .license end),
      copyrightText: "NOASSERTION",
      externalRefs: [{
        referenceCategory: "PACKAGE-MANAGER",
        referenceType: "purl",
        referenceLocator: ("pkg:cargo/" + .name + "@" + .version)
      }]
    })) as $packages
  | {
      spdxVersion: "SPDX-2.3",
      dataLicense: "CC0-1.0",
      SPDXID: "SPDXRef-DOCUMENT",
      name: "RetinaForge dependency inventory",
      documentNamespace: $namespace,
      creationInfo: {creators: ["Tool: scripts/ci/sbom.sh"], created: $created},
      packages: $packages,
      relationships: (
        [$metadata.packages[] | select(.source == null) | .id as $id |
          {spdxElementId: "SPDXRef-DOCUMENT", relationshipType: "DESCRIBES",
           relatedSpdxElement: ($ids[] | select(.id == $id) | .spdxid)}]
        + [$metadata.resolve.nodes[]? as $node | $node.deps[]? as $dep |
          {spdxElementId: ($ids[] | select(.id == $node.id) | .spdxid),
           relationshipType: "DEPENDS_ON",
           relatedSpdxElement: ($ids[] | select(.id == $dep.pkg) | .spdxid)}]
      )
    }
