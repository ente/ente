import type { EnteFile } from "ente-media/file";
import {
    _clusterFaces,
    collectClusterFaceMetas,
    reconcileClusters,
    type ClusterFaceMeta,
} from "ente-new/photos/services/ml/cluster";
import { saveFaceClusters } from "ente-new/photos/services/ml/db";
import type { FaceIndex } from "ente-new/photos/services/ml/face";
import { describe, expect, it, vi } from "vitest";

vi.mock("ente-new/photos/services/user-entity", () => ({
    pullUserEntities: vi.fn(),
    savedCGroups: vi.fn().mockResolvedValue([]),
    updateOrCreateUserEntities: vi.fn(),
}));

const mockSavedFaceClusters = vi
    .fn<() => Promise<unknown[]>>()
    .mockResolvedValue([]);

vi.mock("ente-new/photos/services/ml/db", () => ({
    savedFaceClusters: () => mockSavedFaceClusters(),
    saveFaceClusters: vi.fn(),
}));

const straightDetection = {
    box: { x: 0, y: 0, width: 0.2, height: 0.2 },
    landmarks: [
        { x: 0.3, y: 0.3 }, // left eye
        { x: 0.7, y: 0.3 }, // right eye
        { x: 0.5, y: 0.5 }, // nose
        { x: 0.35, y: 0.75 }, // left mouth
        { x: 0.65, y: 0.75 }, // right mouth
    ],
};

const makeFile = (id: number, creationTime: number): EnteFile =>
    ({ id, metadata: { creationTime } }) as EnteFile;

describe("ML face clustering memory-bounded loading", () => {
    it("collectClusterFaceMetas filters low-quality faces and omits embeddings", () => {
        const metas: ClusterFaceMeta[] = [];
        const faceIndex: FaceIndex = {
            width: 100,
            height: 100,
            faces: [
                {
                    faceID: "1_0",
                    detection: straightDetection,
                    score: 0.9,
                    blur: 100,
                    embedding: [1, 0, 0],
                },
                {
                    faceID: "1_1",
                    detection: straightDetection,
                    score: 0.7, // below 0.8
                    blur: 100,
                    embedding: [0, 1, 0],
                },
                {
                    faceID: "1_2",
                    detection: straightDetection,
                    score: 0.9,
                    blur: 5, // below 10
                    embedding: [0, 0, 1],
                },
            ],
        };

        collectClusterFaceMetas(faceIndex, metas);

        expect(metas).toEqual([{ faceID: "1_0", isBadFace: false }]);
        expect("embedding" in metas[0]!).toBe(false);
    });

    it("skips loading embeddings when all faces are already clustered", async () => {
        mockSavedFaceClusters.mockResolvedValue([
            { id: "cluster_existing", faces: ["1_0", "2_0"] },
        ]);
        const loadFaceIndexesForFileIDs = vi.fn();

        const { clusters, modifiedClusterIDs } = await _clusterFaces(
            [
                { faceID: "1_0", isBadFace: false },
                { faceID: "2_0", isBadFace: false },
            ],
            [makeFile(1, 100), makeFile(2, 200)],
            loadFaceIndexesForFileIDs,
            vi.fn(),
            "ml-sync",
        );

        expect(loadFaceIndexesForFileIDs).not.toHaveBeenCalled();
        expect(clusters).toEqual([
            { id: "cluster_existing", faces: ["1_0", "2_0"] },
        ]);
        expect(modifiedClusterIDs.size).toBe(0);

        await reconcileClusters(clusters, modifiedClusterIDs, "key");
        expect(saveFaceClusters).not.toHaveBeenCalled();
        await reconcileClusters(clusters, new Set(["cluster_existing"]), "key");
        expect(saveFaceClusters).toHaveBeenCalledWith(clusters);
        await reconcileClusters([], modifiedClusterIDs, "key");
        expect(saveFaceClusters).toHaveBeenCalledWith([]);
    });

    it("loads embeddings on demand only for windows with unclustered faces", async () => {
        mockSavedFaceClusters.mockResolvedValueOnce([
            { id: "cluster_existing", faces: ["1_0"] },
        ]);

        const loadFaceIndexesForFileIDs = vi
            .fn<(fileIDs: Set<number>) => Promise<FaceIndex[]>>()
            .mockImplementation((fileIDs: Set<number>) => {
                const results: FaceIndex[] = [];
                for (const id of fileIDs) {
                    results.push({
                        width: 100,
                        height: 100,
                        faces: [
                            {
                                faceID: `${id}_0`,
                                detection: straightDetection,
                                score: 0.95,
                                blur: 250,
                                embedding: [1, 0, 0],
                            },
                        ],
                    });
                }
                return Promise.resolve(results);
            });

        const { clusters, modifiedClusterIDs } = await _clusterFaces(
            [
                { faceID: "1_0", isBadFace: false },
                { faceID: "2_0", isBadFace: false },
            ],
            [makeFile(1, 100), makeFile(2, 200)],
            loadFaceIndexesForFileIDs,
            vi.fn(),
            "ml-sync",
        );

        expect(loadFaceIndexesForFileIDs).toHaveBeenCalledTimes(1);
        expect(loadFaceIndexesForFileIDs).toHaveBeenCalledWith(new Set([1, 2]));
        expect(clusters).toEqual([
            { id: "cluster_existing", faces: ["1_0", "2_0"] },
        ]);
        expect(modifiedClusterIDs.has("cluster_existing")).toBe(true);
    });
});
