import getURL from "discourse/lib/get-url";

/**
 * URL of the member map showing a place, e.g. a donation's pickup location
 *
 * @param {Object} options
 * @param {string} options.place - The place to mark, e.g. "69502 Hemsbach"
 * @param {string} [options.label] - What is located there, e.g. the donation title
 * @param {{lat: number, lng: number}} [options.coordinates] - Position of the
 *   place, so the map need not look it up
 * @param {Array<string>} [options.usernames] - Members shown with their
 *   distance to the place, besides the viewer
 * @returns {string}
 */
export default function memberMapUrl({ place, label, coordinates, usernames }) {
  const params = new URLSearchParams({ target: place });
  if (label) {
    params.set("target_label", label);
  }
  if (coordinates) {
    params.set("target_at", `${coordinates.lat},${coordinates.lng}`);
  }
  if (usernames?.length) {
    params.set("members", usernames.join(","));
  }
  return getURL(`/member-map?${params.toString()}`);
}
