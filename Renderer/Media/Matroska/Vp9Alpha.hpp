// WebM alpha is a second VP9 bitstream. Only the opt-in alpha reader
// interprets BlockMore fields. Payloads stay in the original byte source.
#pragma once

#include "Media/Matroska/Ebml.hpp"
#include "Media/Matroska/MatroskaReader.hpp"

#include <algorithm>
#include <optional>

namespace wallpaper::media
{

class Vp9AlphaBlock {
public:
    struct Payload {
        std::uint64_t offset { 0 };
        std::uint64_t size { 0 };
    };

    // BlockAddID defaults to 1 and may follow the data it describes.
    struct Addition {
        std::optional<std::uint64_t> id;
        std::optional<Payload>       data;
    };

    Vp9AlphaBlock(const ByteSource& source, Error* error) : m_source(source), m_error(error) {}

    bool readField(Addition& more, std::uint32_t id, Payload field) const
    {
        constexpr std::uint32_t kBlockAddId      = 0xEE;
        constexpr std::uint32_t kBlockAdditional = 0xA5;
        if (id == kBlockAdditional) {
            if (more.data) return Fail(m_error, ErrorKind::Corrupt, "duplicate BlockAdditional", field.offset);
            more.data = field;
        }
        if (id != kBlockAddId) return true;
        std::uint8_t bytes[8];
        if (more.id || field.size > sizeof(bytes)) return Fail(m_error, ErrorKind::Corrupt, "invalid BlockAddID", field.offset);
        if (! ReadExact(m_source, field.offset, bytes, field.size)) return Fail(m_error, ErrorKind::Io, "cannot read BlockAddID", field.offset);
        return ebml::ReadUnsigned(ByteReader(bytes, field.size), &more.id.emplace());
    }

    bool accept(const Addition& more, std::uint64_t offset)
    {
        if (more.id.value_or(1) != 1) return true;
        if (m_plane || ! more.data) return Fail(m_error, ErrorKind::Corrupt, "missing or duplicate VP9 alpha data", offset);
        m_plane = more.data;
        return true;
    }

    // ReferenceBlock describes colour only. The mask can have a different
    // key frame interval, so read its own sync flag and picture dimensions.
    bool select(const MatroskaTrack& track, std::uint64_t limit, MatroskaPacket& packet) const
    {
        if (! m_plane || ! m_plane->size) return Fail(m_error, ErrorKind::Corrupt, "missing VP9 alpha plane", packet.offset);
        if (m_plane->size > limit) return Fail(m_error, ErrorKind::LimitExceeded, "oversized VP9 alpha plane", packet.offset);
        Vp9FrameHeader header;
        if (! readHeader(track, header)) return false;
        packet.offset   = m_plane->offset;
        packet.size     = static_cast<std::uint32_t>(m_plane->size);
        packet.keyframe = header.keyFrame;
        return true;
    }

private:
    bool readHeader(const MatroskaTrack& track, Vp9FrameHeader& header) const
    {
        std::uint8_t head[24];
        const auto count = std::min<std::uint64_t>(sizeof(head), m_plane->size);
        if (! ReadExact(m_source, m_plane->offset, head, count)) return Fail(m_error, ErrorKind::Io, "cannot read VP9 alpha header", m_plane->offset);
        if (! ParseVp9UncompressedHeader(head, count, &header, m_error)) return false;
        const bool sameSize = header.width == track.pixelWidth && header.height == track.pixelHeight;
        if (header.keyFrame && ! sameSize) {
            return Fail(m_error, ErrorKind::Unsupported, "VP9 alpha dimensions differ from colour", m_plane->offset);
        }
        return true;
    }

    const ByteSource&      m_source;
    Error*                 m_error;
    std::optional<Payload> m_plane;
};

} // namespace wallpaper::media
