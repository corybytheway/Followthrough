// Created by Cory McCabe
// Use the existing deletion transaction and bearer authentication. The relay
// only accepts JSON bodies for POST. No callback, query string or browser cookie.
export { DELETE as POST } from '../../account/data/route';
