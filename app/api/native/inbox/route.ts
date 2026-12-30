// Created by Cory McCabe
import { nativeStoreRoute } from '@/lib/native-store';
// Authentication follows the actual request path: native bearer or web session.
import { POST as handlePOST } from '../../inbox/route';
export const POST = nativeStoreRoute(handlePOST);
