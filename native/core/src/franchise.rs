//! Directed season inference and unambiguous franchise lineage resolution.
use serde::{Deserialize, Serialize};
use std::collections::{HashSet, VecDeque};

const MAX_NODES: usize = 50_000;

#[derive(Deserialize)]
pub struct Graph {
    pub(crate) nodes: usize,
    #[serde(default)]
    pub(crate) sequence: Vec<(usize, usize)>,
    #[serde(default)]
    pub(crate) parents: Vec<(usize, usize)>,
    #[serde(default)]
    pub(crate) seeds: Vec<(usize, i64)>,
    #[serde(default)]
    pub(crate) split_cours: Vec<usize>,
}

#[derive(Serialize)]
pub struct Result {
    pub(crate) roots: Vec<usize>,
    pub(crate) seasons: Vec<Option<i64>>,
}

struct Parents(Vec<usize>);

impl Parents {
    fn root(&mut self, mut id: usize) -> usize {
        while self.0[id] != id {
            self.0[id] = self.0[self.0[id]];
            id = self.0[id];
        }
        id
    }

    fn join(&mut self, parent: usize, child: usize) {
        let child = self.root(child);
        self.0[child] = self.root(parent);
    }
}

pub fn resolve(graph: Graph) -> Option<Result> {
    let Graph {
        nodes,
        sequence,
        parents,
        seeds,
        split_cours,
    } = graph;
    if nodes > MAX_NODES
        || sequence
            .iter()
            .chain(&parents)
            .any(|&(a, b)| a >= nodes || b >= nodes)
        || seeds.iter().any(|&(id, _)| id >= nodes)
        || split_cours.iter().any(|&id| id >= nodes)
    {
        return None;
    }

    let mut root = Parents((0..nodes).collect());
    for &(left, right) in &sequence {
        root.join(left, right);
    }
    let mut outgoing = vec![Vec::new(); nodes];
    let mut indegree = vec![0; nodes];
    let mut links = HashSet::new();
    for (child, parent) in parents {
        let (child, parent) = (root.root(child), root.root(parent));
        if child != parent && links.insert((child, parent)) {
            indegree[child] += 1;
            outgoing[parent].push(child);
        }
    }

    enum Lineage {
        Missing,
        One(usize),
        Ambiguous,
    }
    let mut lineages: Vec<_> = (0..nodes).map(|_| Lineage::Missing).collect();
    let mut ready = VecDeque::new();
    for (id, count) in indegree.iter().enumerate() {
        if *count == 0 && !outgoing[id].is_empty() {
            lineages[id] = Lineage::One(id);
            ready.push_back(id);
        }
    }
    while let Some(parent) = ready.pop_front() {
        for &child in &outgoing[parent] {
            lineages[child] = match (&lineages[child], &lineages[parent]) {
                (Lineage::Missing, Lineage::One(id)) => Lineage::One(*id),
                (Lineage::One(a), Lineage::One(b)) if a == b => Lineage::One(*a),
                _ => Lineage::Ambiguous,
            };
            indegree[child] -= 1;
            if indegree[child] == 0 {
                ready.push_back(child);
            }
        }
    }
    for (id, lineage) in lineages.into_iter().enumerate() {
        if let Lineage::One(primary) = lineage {
            if indegree[id] == 0 {
                root.join(primary, id);
            }
        }
    }

    let mut seasons = vec![None; nodes];
    let mut ready = VecDeque::new();
    for (id, season) in seeds {
        seasons[id] = Some(season);
        ready.push_back(id);
    }
    let mut counted = HashSet::new();
    let mut incoming = vec![0; nodes];
    let mut outgoing = vec![0; nodes];
    let mut unique = Vec::new();
    for (left, right) in sequence {
        if counted.insert((left, right)) {
            incoming[right] += 1;
            outgoing[left] += 1;
            unique.push((left, right));
        }
    }
    let split: HashSet<_> = split_cours.into_iter().collect();
    let mut adjacent = vec![Vec::new(); nodes];
    for (left, right) in unique {
        if outgoing[left] == 1 && incoming[right] == 1 {
            let delta = i64::from(!split.contains(&right));
            adjacent[left].push((right, delta));
            adjacent[right].push((left, -delta));
        }
    }
    while let Some(id) = ready.pop_front() {
        let season = seasons[id]?;
        for &(next, delta) in &adjacent[id] {
            if seasons[next].is_none() {
                if let Some(value) = season.checked_add(delta).filter(|n| *n >= 1) {
                    seasons[next] = Some(value);
                    ready.push_back(next);
                }
            }
        }
    }
    Some(Result {
        roots: (0..nodes).map(|id| root.root(id)).collect(),
        seasons,
    })
}

#[derive(Deserialize)]
struct AliasEvidence {
    bases: std::collections::HashMap<String, Vec<String>>,
    years: std::collections::HashMap<String, Option<i64>>,
    editions: Vec<(String, Vec<String>, Option<i64>)>,
}

pub fn alias_parents(input: &[u8]) -> Option<Vec<u8>> {
    let evidence: AliasEvidence = serde_json::from_slice(input).ok()?;
    let result: Vec<Option<&str>> = evidence
        .editions
        .iter()
        .map(|(id, aliases, year)| {
            let mut candidates = aliases
                .iter()
                .filter_map(|alias| evidence.bases.get(alias))
                .flatten()
                .map(String::as_str)
                .filter(|candidate| *candidate != id);
            let first = candidates.next()?;
            if candidates.any(|candidate| candidate != first) {
                return None;
            }
            match (evidence.years.get(first)?, year) {
                (Some(base), Some(edition)) if base > edition => None,
                _ => Some(first),
            }
        })
        .collect();
    serde_json::to_vec(&result).ok()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn alias_parents_require_unique_identity_before_comparing_release_years() {
        let result = alias_parents(
            br#"{
            "bases":{"name":["base"],"alt":["base"],"shared":["base","other"],
                     "self":["base","later"]},
            "years":{"base":2010,"other":2030,"later":2020,"earlier":2004,"unknown":null},
            "editions":[["later",["name","alt","self"],2020],["later",["shared"],2020],
                        ["earlier",["name"],2004],["unknown",["name"],null],
                        ["base",["name"],2010],["later",["name"],2005]]
        }"#,
        )
        .unwrap();
        assert_eq!(result, br#"["base",null,null,"base",null,null]"#);
    }

    #[test]
    fn a_crossover_cannot_join_two_franchises_and_cycles_do_not_propagate() {
        let result = resolve(Graph {
            nodes: 9,
            sequence: vec![(0, 1), (1, 2)],
            parents: vec![(3, 0), (3, 4), (5, 3), (6, 1), (7, 8), (8, 7)],
            seeds: vec![(0, 1)],
            split_cours: vec![2],
        })
        .unwrap();
        assert_eq!(result.roots, [0, 0, 0, 3, 4, 5, 0, 7, 8]);
        assert_eq!(&result.seasons[..4], &[Some(1), Some(2), Some(2), None]);
    }
}

/// Resolve a functional graph. IDs are assigned in title-key order by the host,
/// so the smallest member preserves the existing winner for a merge cycle.
pub fn destinations(edges: Vec<Option<usize>>) -> Option<Vec<usize>> {
    let count = edges.len();
    if count > 250_000 || edges.iter().flatten().any(|&slot| slot >= count) {
        return None;
    }
    let mut roots = vec![None; count];
    let mut offsets = vec![None; count];
    let mut path = Vec::new();
    for id in 0..count {
        let mut next = id;
        let root = loop {
            if let Some(done) = roots[next] {
                break done;
            }
            if let Some(offset) = offsets[next] {
                break *path[offset..].iter().min()?;
            }
            offsets[next] = Some(path.len());
            path.push(next);
            match edges[next] {
                Some(there) => next = there,
                None => break next,
            }
        };
        for visited in path.drain(..) {
            roots[visited] = Some(root);
            offsets[visited] = None;
        }
    }
    roots.into_iter().collect()
}

#[cfg(test)]
mod redirect_tests {
    use super::*;

    #[test]
    fn redirected_cycles_choose_the_lowest_in_cycle_not_the_prefix() {
        assert_eq!(
            destinations(vec![Some(4), Some(2), Some(3), Some(1), Some(3), None]),
            Some(vec![1, 1, 1, 1, 1, 5]),
        );
        assert!(destinations(vec![Some(1)]).is_none());
    }
}
