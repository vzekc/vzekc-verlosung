import getURL from "discourse/lib/get-url";

/**
 * URL of the member map showing a place, e.g. a donation's pickup location
 *
 * @param {Object} options
 * @param {string} options.place - The place to mark, e.g. "69502 Hemsbach"
 * @param {string} [options.label] - What is located there, e.g. the donation title
 * @param {Array<string>} [options.usernames] - Show only these members, each
 *   with their distance to the place; without it the viewer's own distance is shown
 * @returns {string}
 */
export default function memberMapUrl({ place, label, usernames }) {
  const params = new URLSearchParams({ target: place });
  if (label) {
    params.set("target_label", label);
  }
  if (usernames?.length) {
    params.set("members", usernames.join(","));
  }
  return getURL(`/member-map?${params.toString()}`);
}
