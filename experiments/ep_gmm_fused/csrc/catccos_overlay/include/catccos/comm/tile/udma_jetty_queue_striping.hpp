// Copyright (c) 2026 Huawei Technologies Co., Ltd.
#pragma once

#include <cstdint>
#include "catlass/catlass.hpp"
#include "shmem.h"

namespace Catccos::Comm::Tile {

CATLASS_HOST_DEVICE
bool UseJettyQueueStripingForPeer(uint32_t self, uint32_t peer, uint32_t ranksPerNode)
{
    return ranksPerNode != 0 && self / ranksPerNode != peer / ranksPerNode;
}

// Source and destination must both be contiguous. The two Jetty send queues belong to the same
// remote peer and have a single posting AIV. Queue index 0 gets any remainder after division by four.
template <bool Put>
CATLASS_DEVICE
void JettyQueueStripingRows(__gm__ uint8_t* dst, __gm__ uint8_t* src, uint32_t rows, uint32_t rowBytes, uint32_t peer)
{
    const uint32_t secondRows = rows / 4;
    const uint32_t firstBytes = (rows - secondRows) * rowBytes;
    const uint32_t secondBytes = secondRows * rowBytes;
    auto scratch = static_cast<__ubuf__ uint8_t*>(nullptr);
    if (firstBytes != 0) {
        if constexpr (Put) {
            aclshmemx_udma_qp_put_nbi<uint8_t, PIPE_S>(dst, src, scratch, firstBytes, peer, 0, 0);
        } else {
            aclshmemx_udma_qp_get_nbi<uint8_t, PIPE_S>(dst, src, scratch, firstBytes, peer, 0, 0);
        }
    }
    if (secondBytes != 0) {
        if constexpr (Put) {
            aclshmemx_udma_qp_put_nbi<uint8_t, PIPE_S>(dst + firstBytes, src + firstBytes, scratch, secondBytes, peer, 1, 0);
        } else {
            aclshmemx_udma_qp_get_nbi<uint8_t, PIPE_S>(dst + firstBytes, src + firstBytes, scratch, secondBytes, peer, 1, 0);
        }
    }
}

CATLASS_DEVICE
void JettyQueueStripingPutRows(__gm__ uint8_t* dst, __gm__ uint8_t* src, uint32_t rows, uint32_t rowBytes, uint32_t peer)
{
    JettyQueueStripingRows<true>(dst, src, rows, rowBytes, peer);
}

CATLASS_DEVICE
void JettyQueueStripingGetRows(__gm__ uint8_t* dst, __gm__ uint8_t* src, uint32_t rows, uint32_t rowBytes, uint32_t peer)
{
    JettyQueueStripingRows<false>(dst, src, rows, rowBytes, peer);
}

CATLASS_DEVICE
void FinishJettyQueueStripingPeer(uint32_t peer)
{
    aclshmemx_udma_qp_quiet(peer, 0);
    aclshmemx_udma_qp_quiet(peer, 1);
}

// Direct Jetty queue striping PUTs bypass CommBlock's pending-copy tracking. Before publishing
// a receive counter, drain both explicit Jetty send queues as well as the ordinary block loop.
// Intermediate peers keep the MTE event loop open; the last peer closes it once.
template <class CommBlock>
CATLASS_DEVICE
void CompleteExportPeer(CommBlock& block, uint32_t peer, bool useJettyQueueStriping, bool finalizeLoop)
{
    if (finalizeLoop) {
        block.FinalizeBlockLoop();
    }
    if (useJettyQueueStriping) {
        FinishJettyQueueStripingPeer(peer);
    } else if (!finalizeLoop) {
        block.CompleteForSignal();
    }
}

}  // namespace Catccos::Comm::Tile
